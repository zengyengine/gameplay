//! Generic interaction discovery and execution.
//!
//! Players and NPCs use the same registry. Distance is supplied by the caller,
//! so the module does not depend on keyboard, mouse, UI, or a physics provider.

const std = @import("std");
const conditions = @import("conditions");

/// One registered interaction.
pub const Interaction = struct {
    id: []const u8,
    priority: i32 = 0,
    max_distance: f32 = 2.5,
    duration_ticks: u32 = 0,
    /// Optional Foundation condition. Borrowed for the lifetime of the registration.
    condition: ?conditions.Condition = null,
};

/// Why an interaction cannot run.
pub const Reason = enum {
    available,
    unknown,
    too_far,
    condition_failed,
    busy,
    cancelled,
};

/// Handle identifying one interaction session.
pub const Handle = struct {
    index: u32,
    generation: u32,
};

/// Session lifecycle.
pub const Status = enum {
    running,
    completed,
    cancelled,
};

/// Discovery query. `distance` returns null when the target position is unknown.
pub const Query = struct {
    actor: u64,
    distance: *const fn (?*const anyopaque, u64) ?f32,
    context: ?*const anyopaque = null,
    /// Required when any discovered interaction carries a condition.
    conditions: ?*const conditions.Context = null,
};

/// One discovered interaction, including unavailable offers.
pub const Candidate = struct {
    target: u64,
    id: []const u8,
    priority: i32,
    distance: f32,
    reason: Reason,
};

/// Errors returned by the interaction system.
pub const Error = error{
    EmptyId,
    UnknownInteraction,
    DuplicateInteraction,
    InvalidQuery,
    Unavailable,
    Busy,
    OutOfMemory,
};

const Offer = struct {
    target: u64,
    interaction: Interaction,
    id: []u8,
};

const Session = struct {
    generation: u32 = 1,
    occupied: bool = false,
    actor: u64 = 0,
    target: u64 = 0,
    id: []const u8 = "",
    duration_ticks: u32 = 0,
    elapsed_ticks: u32 = 0,
    status: Status = .running,
};

/// Owned interaction registry and sessions.
pub const System = struct {
    allocator: std.mem.Allocator,
    offers: std.ArrayList(Offer) = .empty,
    sessions: std.ArrayList(Session) = .empty,

    /// Creates an empty system.
    pub fn init(allocator: std.mem.Allocator) System {
        return .{ .allocator = allocator };
    }

    /// Releases registrations and sessions.
    pub fn deinit(self: *System) void {
        for (self.offers.items) |offer| self.allocator.free(offer.id);
        self.offers.deinit(self.allocator);
        self.sessions.deinit(self.allocator);
        self.* = undefined;
    }

    /// Registers `interaction` on `target`. The id is copied. The condition is borrowed.
    /// The same id cannot be registered twice on one target.
    pub fn register(self: *System, target: u64, interaction: Interaction) Error!void {
        if (interaction.id.len == 0) return error.EmptyId;
        if (self.findOffer(target, interaction.id) != null) return error.DuplicateInteraction;
        const id = try self.allocator.dupe(u8, interaction.id);
        errdefer self.allocator.free(id);
        var stored = interaction;
        stored.id = id;
        try self.offers.append(self.allocator, .{
            .target = target,
            .interaction = stored,
            .id = id,
        });
    }

    /// Discovers interactions and sorts available offers first, then by priority.
    /// The caller owns the returned slice.
    pub fn discover(self: *const System, allocator: std.mem.Allocator, query: Query) Error![]Candidate {
        var list: std.ArrayList(Candidate) = .empty;
        errdefer list.deinit(allocator);
        for (self.offers.items) |offer| {
            const reason = self.reasonFor(query, offer);
            const distance = query.distance(query.context, offer.target) orelse std.math.inf(f32);
            try list.append(allocator, .{
                .target = offer.target,
                .id = offer.id,
                .priority = offer.interaction.priority,
                .distance = distance,
                .reason = reason,
            });
        }
        std.mem.sort(Candidate, list.items, {}, candidateLessThan);
        return list.toOwnedSlice(allocator);
    }

    /// Starts an interaction when it is available. One actor may run one session.
    /// `query.actor` must match `actor`.
    pub fn begin(self: *System, actor: u64, target: u64, id: []const u8, query: Query) Error!Handle {
        if (query.actor != actor) return error.InvalidQuery;
        if (self.activeSession(actor) != null) return error.Busy;
        const offer = self.findOffer(target, id) orelse return error.UnknownInteraction;
        const reason = self.reasonFor(query, offer);
        if (reason != .available) return error.Unavailable;
        const handle = try self.allocSession();
        var session = &self.sessions.items[handle.index];
        session.occupied = true;
        session.actor = actor;
        session.target = target;
        session.id = offer.id;
        session.duration_ticks = offer.interaction.duration_ticks;
        session.elapsed_ticks = 0;
        session.status = if (session.duration_ticks == 0) .completed else .running;
        return handle;
    }

    /// Reports why `id` on `target` is unavailable, or `.available`.
    pub fn availability(self: *const System, target: u64, id: []const u8, query: Query) Reason {
        const offer = self.findOffer(target, id) orelse return .unknown;
        return self.reasonFor(query, offer);
    }

    /// Advances running sessions and completes those that reach their duration.
    pub fn tick(self: *System, ticks: u32) void {
        if (ticks == 0) return;
        for (self.sessions.items) |*session| {
            if (!session.occupied or session.status != .running) continue;
            session.elapsed_ticks +|= ticks;
            if (session.elapsed_ticks >= session.duration_ticks) {
                session.elapsed_ticks = session.duration_ticks;
                session.status = .completed;
            }
        }
    }

    /// Cancels a running session.
    pub fn cancel(self: *System, handle: Handle) bool {
        const session = self.sessionMut(handle) orelse return false;
        if (session.status != .running) return false;
        session.status = .cancelled;
        return true;
    }

    /// Current session status, or null when the handle is stale.
    pub fn status(self: *const System, handle: Handle) ?Status {
        const session = self.sessionConst(handle) orelse return null;
        return session.status;
    }

    /// Session progress in `[0, 1]`.
    pub fn progress(self: *const System, handle: Handle) ?f32 {
        const session = self.sessionConst(handle) orelse return null;
        if (session.status == .completed) return 1;
        if (session.status == .cancelled or session.duration_ticks == 0) return 0;
        const ratio = @as(f32, @floatFromInt(session.elapsed_ticks)) / @as(f32, @floatFromInt(session.duration_ticks));
        return std.math.clamp(ratio, 0, 1);
    }

    fn reasonFor(self: *const System, query: Query, offer: Offer) Reason {
        if (self.activeSession(query.actor) != null) return .busy;
        const distance = query.distance(query.context, offer.target) orelse return .too_far;
        if (!(distance <= offer.interaction.max_distance)) return .too_far;
        if (offer.interaction.condition) |condition| {
            const context = query.conditions orelse return .condition_failed;
            if (!conditions.evaluate(condition, context)) return .condition_failed;
        }
        return .available;
    }

    fn findOffer(self: *const System, target: u64, id: []const u8) ?Offer {
        for (self.offers.items) |offer| {
            if (offer.target == target and std.mem.eql(u8, offer.id, id)) return offer;
        }
        return null;
    }

    fn activeSession(self: *const System, actor: u64) ?Handle {
        for (self.sessions.items, 0..) |session, i| {
            if (session.occupied and session.actor == actor and session.status == .running) {
                return .{ .index = @intCast(i), .generation = session.generation };
            }
        }
        return null;
    }

    fn allocSession(self: *System) Error!Handle {
        for (self.sessions.items, 0..) |session, i| {
            if (!session.occupied) {
                return .{ .index = @intCast(i), .generation = session.generation };
            }
        }
        const index: u32 = @intCast(self.sessions.items.len);
        try self.sessions.append(self.allocator, .{});
        return .{ .index = index, .generation = 1 };
    }

    fn sessionConst(self: *const System, handle: Handle) ?*const Session {
        if (handle.index >= self.sessions.items.len) return null;
        const session = &self.sessions.items[handle.index];
        if (!session.occupied or session.generation != handle.generation) return null;
        return session;
    }

    fn sessionMut(self: *System, handle: Handle) ?*Session {
        if (handle.index >= self.sessions.items.len) return null;
        const session = &self.sessions.items[handle.index];
        if (!session.occupied or session.generation != handle.generation) return null;
        return session;
    }
};

fn candidateLessThan(_: void, a: Candidate, b: Candidate) bool {
    const a_ok = a.reason == .available;
    const b_ok = b.reason == .available;
    if (a_ok != b_ok) return a_ok;
    if (a.priority != b.priority) return a.priority > b.priority;
    if (a.distance != b.distance) return a.distance < b.distance;
    if (a.target != b.target) return a.target < b.target;
    return std.mem.lessThan(u8, a.id, b.id);
}

const DistanceState = struct {
    distance: f32,
};

fn fixedDistance(context: ?*const anyopaque, _: u64) ?f32 {
    const state: *const DistanceState = @ptrCast(@alignCast(context.?));
    return state.distance;
}

test "discover, priority, distance, progress, and cancel" {
    var system = System.init(std.testing.allocator);
    defer system.deinit();
    try system.register(1, .{ .id = "open", .priority = 10, .max_distance = 2.5, .duration_ticks = 0 });
    try system.register(2, .{ .id = "sit", .priority = 1, .max_distance = 2.5, .duration_ticks = 4 });

    var near = DistanceState{ .distance = 1 };
    const query = Query{ .actor = 9, .distance = fixedDistance, .context = &near };
    const found = try system.discover(std.testing.allocator, query);
    defer std.testing.allocator.free(found);
    try std.testing.expectEqual(@as(usize, 2), found.len);
    try std.testing.expectEqualStrings("open", found[0].id);
    try std.testing.expectEqual(Reason.available, found[0].reason);

    const opened = try system.begin(9, 1, "open", query);
    try std.testing.expectEqual(Status.completed, system.status(opened).?);

    var far = DistanceState{ .distance = 8 };
    const far_query = Query{ .actor = 8, .distance = fixedDistance, .context = &far };
    try std.testing.expectEqual(Reason.too_far, system.availability(2, "sit", far_query));

    const sit_query = Query{ .actor = 8, .distance = fixedDistance, .context = &near };
    const sit = try system.begin(8, 2, "sit", sit_query);
    system.tick(2);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), system.progress(sit).?, 1e-5);
    try std.testing.expect(system.cancel(sit));
    try std.testing.expectEqual(Status.cancelled, system.status(sit).?);
}

test "conditions are optional and fail closed when the context is absent" {
    var system = System.init(std.testing.allocator);
    defer system.deinit();
    const rule = conditions.Condition{ .constant = false };
    try system.register(1, .{ .id = "locked", .condition = rule });

    var near = DistanceState{ .distance = 1 };
    const without_context = Query{ .actor = 1, .distance = fixedDistance, .context = &near };
    try std.testing.expectEqual(Reason.condition_failed, system.availability(1, "locked", without_context));

    const context = conditions.Context{};
    const with_context = Query{
        .actor = 1,
        .distance = fixedDistance,
        .context = &near,
        .conditions = &context,
    };
    try std.testing.expectEqual(Reason.condition_failed, system.availability(1, "locked", with_context));
}

test "discover reports busy while the actor already has a session" {
    var system = System.init(std.testing.allocator);
    defer system.deinit();
    try system.register(2, .{ .id = "sit", .duration_ticks = 4 });

    var near = DistanceState{ .distance = 1 };
    const query = Query{ .actor = 8, .distance = fixedDistance, .context = &near };
    const sit = try system.begin(8, 2, "sit", query);
    try std.testing.expectEqual(Status.running, system.status(sit).?);
    try std.testing.expectEqual(Reason.busy, system.availability(2, "sit", query));

    const found = try system.discover(std.testing.allocator, query);
    defer std.testing.allocator.free(found);
    try std.testing.expectEqual(@as(usize, 1), found.len);
    try std.testing.expectEqual(Reason.busy, found[0].reason);
    try std.testing.expectError(error.Busy, system.begin(8, 2, "sit", query));
}

test "duplicate registration and mismatched query actor are rejected" {
    var system = System.init(std.testing.allocator);
    defer system.deinit();
    try system.register(1, .{ .id = "open", .duration_ticks = 2 });
    try std.testing.expectError(error.DuplicateInteraction, system.register(1, .{ .id = "open" }));

    var near = DistanceState{ .distance = 1 };
    const query = Query{ .actor = 4, .distance = fixedDistance, .context = &near };
    const other = Query{ .actor = 9, .distance = fixedDistance, .context = &near };
    try std.testing.expectError(error.InvalidQuery, system.begin(4, 1, "open", other));
    const session = try system.begin(4, 1, "open", query);
    try std.testing.expectEqual(Status.running, system.status(session).?);
}
