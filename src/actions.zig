//! Actions with an explicit lifecycle, progress, and conflict policy.
//!
//! States move from pending to running, then to completed, failed, or cancelled.
//! Pending actions may also cancel before they start. The module is independent
//! of input devices and of a Zengy `App`.

const std = @import("std");

/// Handle identifying one live action record.
pub const Handle = struct {
    index: u32,
    generation: u32,
};

/// Lifecycle of one action.
pub const Status = enum {
    pending,
    running,
    completed,
    failed,
    cancelled,
};

/// How a new action treats another action in the same conflict group.
pub const ConflictPolicy = enum {
    /// Fail the new action when the group is busy.
    reject,
    /// Cancel the busy action and start the new one.
    interrupt,
    /// Keep the new action pending until the group is free.
    queue,
};

/// Optional precondition. Returning false fails the action when it would start.
pub const Precondition = *const fn (?*const anyopaque) bool;

/// Description used when submitting an action.
pub const Spec = struct {
    id: []const u8,
    owner: u64,
    duration_ticks: u32 = 0,
    conflict_group: u32 = 0,
    conflict_policy: ConflictPolicy = .reject,
    context: ?*const anyopaque = null,
    precondition: ?Precondition = null,
    /// Actions that must complete before this one starts. Copied during submit.
    depends_on: []const Handle = &.{},
};

/// Completion notification. `id` is borrowed until the scheduler reuses the slot.
pub const Event = struct {
    handle: Handle,
    owner: u64,
    id: []const u8,
    status: Status,
    interrupted: bool = false,
};

/// Errors returned by scheduler operations.
pub const Error = error{
    EmptyId,
    UnknownAction,
    InvalidState,
    OutOfMemory,
};

const Kind = enum { single, sequence, parallel };

const Slot = struct {
    generation: u32 = 1,
    occupied: bool = false,
    id: []u8 = &.{},
    owner: u64 = 0,
    status: Status = .pending,
    duration_ticks: u32 = 0,
    elapsed_ticks: u32 = 0,
    conflict_group: u32 = 0,
    conflict_policy: ConflictPolicy = .reject,
    context: ?*const anyopaque = null,
    precondition: ?Precondition = null,
    kind: Kind = .single,
    parent: ?Handle = null,
    children: std.ArrayList(Handle) = .empty,
    next_child: usize = 0,
    dependencies: std.ArrayList(Handle) = .empty,
    queued: bool = false,
};

/// Owned action scheduler.
pub const Scheduler = struct {
    allocator: std.mem.Allocator,
    slots: std.ArrayList(Slot) = .empty,
    free_list: std.ArrayList(u32) = .empty,
    events: std.ArrayList(Event) = .empty,

    /// Creates an empty scheduler.
    pub fn init(allocator: std.mem.Allocator) Scheduler {
        return .{ .allocator = allocator };
    }

    /// Releases action storage and pending events.
    pub fn deinit(self: *Scheduler) void {
        for (self.slots.items) |*slot| self.freeSlot(slot);
        self.slots.deinit(self.allocator);
        self.free_list.deinit(self.allocator);
        self.events.deinit(self.allocator);
        self.* = undefined;
    }

    /// Submits one action and starts it when nothing blocks it.
    pub fn submit(self: *Scheduler, spec: Spec) Error!Handle {
        for (spec.depends_on) |dependency| {
            if (self.slotConst(dependency) == null) return error.UnknownAction;
        }
        const handle = try self.alloc(spec, .single);
        self.tryStart(handle);
        return handle;
    }

    /// Submits child actions that run one after another under one parent.
    pub fn submitSequence(self: *Scheduler, owner: u64, id: []const u8, steps: []const Spec) Error!Handle {
        return self.submitComposite(owner, id, steps, .sequence);
    }

    /// Submits child actions that run together under one parent.
    pub fn submitParallel(self: *Scheduler, owner: u64, id: []const u8, steps: []const Spec) Error!Handle {
        return self.submitComposite(owner, id, steps, .parallel);
    }

    /// Keeps `child` waiting until `dependency` completes. A failed dependency fails the child.
    ///
    /// `child` may be pending or running. A running child is parked as pending.
    /// A dependency that already completed is accepted. Completed, failed, and
    /// cancelled children return `error.InvalidState`. A self-dependency or a
    /// dependency cycle also returns `error.InvalidState`.
    pub fn depend(self: *Scheduler, child: Handle, dependency: Handle) Error!void {
        const slot = self.slotMut(child) orelse return error.UnknownAction;
        if (slot.status != .pending and slot.status != .running) return error.InvalidState;
        const current = self.status(dependency) orelse return error.UnknownAction;
        if (child.index == dependency.index and child.generation == dependency.generation) return error.InvalidState;
        if (try self.reaches(dependency, child)) return error.InvalidState;
        try slot.dependencies.append(self.allocator, dependency);
        switch (current) {
            .completed => {
                if (slot.status == .pending) self.tryStart(child);
            },
            .failed, .cancelled => self.finish(child, .failed, false),
            .pending, .running => {
                if (slot.status == .running) slot.status = .pending;
            },
        }
    }

    /// Advances running actions and starts pending actions that are no longer blocked.
    pub fn tick(self: *Scheduler, ticks: u32) void {
        if (ticks == 0) return;
        const running = self.allocator.alloc(Handle, self.slots.items.len) catch return;
        defer self.allocator.free(running);
        var running_count: usize = 0;
        for (self.slots.items, 0..) |slot, i| {
            if (!slot.occupied or slot.status != .running or slot.kind != .single) continue;
            running[running_count] = .{ .index = @intCast(i), .generation = slot.generation };
            running_count += 1;
        }
        for (running[0..running_count]) |handle| {
            const slot = self.slotMut(handle) orelse continue;
            if (slot.status != .running) continue;
            slot.elapsed_ticks +|= ticks;
            if (slot.elapsed_ticks >= slot.duration_ticks) self.finish(handle, .completed, false);
        }
        self.startReady();
    }

    /// Cancels a pending or running action. Children of a composite are cancelled too.
    pub fn cancel(self: *Scheduler, handle: Handle) bool {
        const slot = self.slotConst(handle) orelse return false;
        if (slot.status != .pending and slot.status != .running) return false;
        self.finish(handle, .cancelled, false);
        return true;
    }

    /// Interrupts a running action. Pending actions are left unchanged.
    pub fn interrupt(self: *Scheduler, handle: Handle) bool {
        const slot = self.slotConst(handle) orelse return false;
        if (slot.status != .running) return false;
        self.finish(handle, .cancelled, true);
        return true;
    }

    /// Marks a running action as failed.
    pub fn fail(self: *Scheduler, handle: Handle) bool {
        const slot = self.slotConst(handle) orelse return false;
        if (slot.status != .running) return false;
        self.finish(handle, .failed, false);
        return true;
    }

    /// Current status, or null when the handle is stale.
    pub fn status(self: *const Scheduler, handle: Handle) ?Status {
        const slot = self.slotConst(handle) orelse return null;
        return slot.status;
    }

    /// Progress in `[0, 1]`. Completed actions report 1. Unknown handles return null.
    pub fn progress(self: *const Scheduler, handle: Handle) ?f32 {
        const slot = self.slotConst(handle) orelse return null;
        return switch (slot.status) {
            .completed => 1,
            .failed, .cancelled, .pending => 0,
            .running => if (slot.kind != .single) self.compositeProgress(slot) else progressOf(slot),
        };
    }

    /// Copies completion events into `out` and clears the scheduler queue.
    pub fn drainEvents(self: *Scheduler, out: *std.ArrayList(Event)) Error!void {
        try out.appendSlice(self.allocator, self.events.items);
        self.events.clearRetainingCapacity();
    }

    fn submitComposite(self: *Scheduler, owner: u64, id: []const u8, steps: []const Spec, kind: Kind) Error!Handle {
        if (id.len == 0 or steps.len == 0) return error.EmptyId;
        for (steps) |step| {
            if (step.id.len == 0) return error.EmptyId;
            for (step.depends_on) |dependency| {
                if (self.slotConst(dependency) == null) return error.UnknownAction;
            }
        }
        const parent = try self.alloc(.{ .id = id, .owner = owner }, kind);
        errdefer self.abandonTree(parent);
        for (steps) |step| {
            var child_spec = step;
            child_spec.owner = owner;
            const child = try self.alloc(child_spec, .single);
            self.slotMut(child).?.parent = parent;
            self.slotMut(parent).?.children.append(self.allocator, child) catch |err| {
                self.abandon(child);
                return err;
            };
        }
        self.tryStart(parent);
        return parent;
    }

    fn startReady(self: *Scheduler) void {
        var index: usize = 0;
        while (index < self.slots.items.len) : (index += 1) {
            const handle = self.handleAt(index) orelse continue;
            const slot = self.slotConst(handle) orelse continue;
            if (slot.status != .pending) continue;
            if (slot.parent) |parent| {
                const parent_slot = self.slotConst(parent) orelse continue;
                if (parent_slot.status != .running) continue;
                if (parent_slot.kind == .sequence) {
                    if (parent_slot.next_child >= parent_slot.children.items.len) continue;
                    const current = parent_slot.children.items[parent_slot.next_child];
                    if (current.index != handle.index or current.generation != handle.generation) continue;
                }
            }
            self.tryStart(handle);
        }
    }

    fn tryStart(self: *Scheduler, handle: Handle) void {
        const slot = self.slotMut(handle) orelse return;
        if (slot.status != .pending) return;
        if (slot.conflict_group != 0) {
            if (self.busyGroup(slot.owner, slot.conflict_group, handle)) |other| {
                switch (slot.conflict_policy) {
                    .reject => {
                        self.finish(handle, .failed, false);
                        return;
                    },
                    .interrupt => self.finish(other, .cancelled, true),
                    .queue => {
                        slot.queued = true;
                        return;
                    },
                }
            }
        }
        slot.queued = false;
        switch (self.dependencyState(slot)) {
            .waiting => return,
            .broken => {
                self.finish(handle, .failed, false);
                return;
            },
            .ready => {},
        }
        if (slot.precondition) |precondition| {
            if (!precondition(slot.context)) {
                self.finish(handle, .failed, false);
                return;
            }
        }
        slot.queued = false;
        slot.status = .running;
        if (slot.kind == .sequence) {
            self.resumeSequence(handle);
        } else if (slot.kind == .parallel) {
            self.resumeParallel(handle);
        } else if (slot.duration_ticks == 0) {
            self.finish(handle, .completed, false);
        }
    }

    fn resumeSequence(self: *Scheduler, parent: Handle) void {
        const slot = self.slotMut(parent) orelse return;
        if (slot.next_child >= slot.children.items.len) {
            self.finish(parent, .completed, false);
            return;
        }
        const child = slot.children.items[slot.next_child];
        switch (self.status(child) orelse .failed) {
            .completed => self.startChild(parent, slot.next_child + 1),
            .pending => self.tryStart(child),
            .running => {},
            .failed => self.finish(parent, .failed, false),
            .cancelled => self.finish(parent, .cancelled, false),
        }
    }

    fn resumeParallel(self: *Scheduler, parent: Handle) void {
        const slot = self.slotConst(parent) orelse return;
        for (slot.children.items) |child| {
            if (self.status(child) == .pending) self.tryStart(child);
        }
        self.finishParallelIfReady(parent);
    }

    fn finishParallelIfReady(self: *Scheduler, parent: Handle) void {
        const slot = self.slotConst(parent) orelse return;
        if (slot.status != .running or slot.kind != .parallel) return;
        for (slot.children.items) |child| {
            if (self.status(child) != .completed) return;
        }
        self.finish(parent, .completed, false);
    }

    fn startChild(self: *Scheduler, parent: Handle, child_index: usize) void {
        const slot = self.slotMut(parent) orelse return;
        if (child_index >= slot.children.items.len) {
            self.finish(parent, .completed, false);
            return;
        }
        slot.next_child = child_index;
        self.tryStart(slot.children.items[child_index]);
    }

    fn finish(self: *Scheduler, handle: Handle, next_status: Status, interrupted: bool) void {
        const slot = self.slotMut(handle) orelse return;
        if (slot.status == .completed or slot.status == .failed or slot.status == .cancelled) return;
        slot.status = next_status;
        if (next_status == .completed) slot.elapsed_ticks = slot.duration_ticks;
        const parent = slot.parent;
        const kind_children = slot.children.items;
        if (next_status != .completed) {
            for (kind_children) |child| {
                if (self.status(child)) |child_status| {
                    if (child_status == .pending or child_status == .running) self.finish(child, .cancelled, interrupted);
                }
            }
        }
        self.events.append(self.allocator, .{
            .handle = handle,
            .owner = slot.owner,
            .id = slot.id,
            .status = next_status,
            .interrupted = interrupted,
        }) catch {};
        if (parent) |parent_handle| self.onChildFinished(parent_handle, handle, next_status);
        if (next_status == .completed or next_status == .failed or next_status == .cancelled) self.startReady();
    }

    fn onChildFinished(self: *Scheduler, parent: Handle, child: Handle, child_status: Status) void {
        const slot = self.slotMut(parent) orelse return;
        if (slot.status == .pending) return;
        if (slot.status != .running) return;
        if (child_status != .completed) {
            self.finish(parent, if (child_status == .cancelled) .cancelled else .failed, false);
            return;
        }
        if (slot.kind == .sequence) {
            self.startChild(parent, slot.next_child + 1);
            return;
        }
        for (slot.children.items) |item| {
            if (self.status(item) != .completed) return;
        }
        _ = child;
        self.finish(parent, .completed, false);
    }

    fn reaches(self: *const Scheduler, from: Handle, target: Handle) Error!bool {
        var pending: std.ArrayList(Handle) = .empty;
        defer pending.deinit(self.allocator);
        try pending.append(self.allocator, from);
        var cursor: usize = 0;
        while (cursor < pending.items.len) : (cursor += 1) {
            const handle = pending.items[cursor];
            if (handle.index == target.index and handle.generation == target.generation) return true;
            const slot = self.slotConst(handle) orelse continue;
            for (slot.dependencies.items) |dependency| {
                var seen = false;
                for (pending.items) |item| {
                    if (item.index == dependency.index and item.generation == dependency.generation) {
                        seen = true;
                        break;
                    }
                }
                if (!seen) try pending.append(self.allocator, dependency);
            }
        }
        return false;
    }

    fn dependencyState(self: *const Scheduler, slot: *const Slot) enum { ready, waiting, broken } {
        for (slot.dependencies.items) |dependency| {
            const current = self.status(dependency) orelse return .broken;
            switch (current) {
                .completed => {},
                .failed, .cancelled => return .broken,
                .pending, .running => return .waiting,
            }
        }
        return .ready;
    }

    fn busyGroup(self: *const Scheduler, owner: u64, group: u32, except: Handle) ?Handle {
        for (self.slots.items, 0..) |slot, i| {
            if (!slot.occupied or slot.owner != owner or slot.conflict_group != group) continue;
            const handle = Handle{ .index = @intCast(i), .generation = slot.generation };
            if (handle.index == except.index and handle.generation == except.generation) continue;
            if (slot.status == .running or (slot.status == .pending and !slot.queued)) return handle;
        }
        return null;
    }

    fn compositeProgress(self: *const Scheduler, slot: *const Slot) f32 {
        if (slot.children.items.len == 0) return 0;
        var total: f32 = 0;
        for (slot.children.items) |child| total += self.progress(child) orelse 0;
        return total / @as(f32, @floatFromInt(slot.children.items.len));
    }

    fn alloc(self: *Scheduler, spec: Spec, kind: Kind) Error!Handle {
        if (spec.id.len == 0) return error.EmptyId;
        for (spec.depends_on) |dependency| {
            if (self.slotConst(dependency) == null) return error.UnknownAction;
        }
        const id = try self.allocator.dupe(u8, spec.id);
        var id_owned = true;
        errdefer if (id_owned) self.allocator.free(id);
        const handle = try self.allocHandle();
        var slot = &self.slots.items[handle.index];
        slot.occupied = true;
        slot.id = id;
        id_owned = false;
        errdefer self.abandon(handle);
        slot.owner = spec.owner;
        slot.status = .pending;
        slot.duration_ticks = spec.duration_ticks;
        slot.elapsed_ticks = 0;
        slot.conflict_group = spec.conflict_group;
        slot.conflict_policy = spec.conflict_policy;
        slot.context = spec.context;
        slot.precondition = spec.precondition;
        slot.kind = kind;
        slot.parent = null;
        slot.children = .empty;
        slot.next_child = 0;
        slot.dependencies = .empty;
        slot.queued = false;
        for (spec.depends_on) |dependency| {
            try slot.dependencies.append(self.allocator, dependency);
        }
        return handle;
    }

    fn allocHandle(self: *Scheduler) Error!Handle {
        if (self.free_list.pop()) |index| {
            return .{ .index = index, .generation = self.slots.items[index].generation };
        }
        const index: u32 = @intCast(self.slots.items.len);
        try self.slots.append(self.allocator, .{});
        return .{ .index = index, .generation = 1 };
    }

    fn handleAt(self: *const Scheduler, index: usize) ?Handle {
        const slot = self.slots.items[index];
        if (!slot.occupied) return null;
        return .{ .index = @intCast(index), .generation = slot.generation };
    }

    fn slotConst(self: *const Scheduler, handle: Handle) ?*const Slot {
        if (handle.index >= self.slots.items.len) return null;
        const slot = &self.slots.items[handle.index];
        if (!slot.occupied or slot.generation != handle.generation) return null;
        return slot;
    }

    fn slotMut(self: *Scheduler, handle: Handle) ?*Slot {
        if (handle.index >= self.slots.items.len) return null;
        const slot = &self.slots.items[handle.index];
        if (!slot.occupied or slot.generation != handle.generation) return null;
        return slot;
    }

    fn freeSlot(self: *Scheduler, slot: *Slot) void {
        if (slot.id.len != 0) self.allocator.free(slot.id);
        slot.children.deinit(self.allocator);
        slot.dependencies.deinit(self.allocator);
        slot.* = .{};
    }

    fn abandon(self: *Scheduler, handle: Handle) void {
        const slot = self.slotMut(handle) orelse return;
        const generation = slot.generation;
        self.freeSlot(slot);
        slot.generation = generation;
        self.free_list.append(self.allocator, handle.index) catch {};
    }

    fn abandonTree(self: *Scheduler, handle: Handle) void {
        const slot = self.slotMut(handle) orelse return;
        while (slot.children.pop()) |child| self.abandon(child);
        self.abandon(handle);
    }
};

fn progressOf(slot: *const Slot) f32 {
    if (slot.duration_ticks == 0) return 1;
    const ratio = @as(f32, @floatFromInt(slot.elapsed_ticks)) / @as(f32, @floatFromInt(slot.duration_ticks));
    return std.math.clamp(ratio, 0, 1);
}

fn alwaysFail(_: ?*const anyopaque) bool {
    return false;
}

test "duration, cancel, interrupt, and precondition" {
    var scheduler = Scheduler.init(std.testing.allocator);
    defer scheduler.deinit();

    const open = try scheduler.submit(.{ .id = "open", .owner = 1, .duration_ticks = 4 });
    try std.testing.expectEqual(Status.running, scheduler.status(open).?);
    scheduler.tick(2);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), scheduler.progress(open).?, 1e-5);
    scheduler.tick(2);
    try std.testing.expectEqual(Status.completed, scheduler.status(open).?);

    const hold = try scheduler.submit(.{ .id = "hold", .owner = 1, .duration_ticks = 5 });
    try std.testing.expect(scheduler.cancel(hold));
    try std.testing.expectEqual(Status.cancelled, scheduler.status(hold).?);

    const running = try scheduler.submit(.{ .id = "move", .owner = 2, .duration_ticks = 3 });
    try std.testing.expect(scheduler.interrupt(running));
    try std.testing.expectEqual(Status.cancelled, scheduler.status(running).?);

    const blocked = try scheduler.submit(.{
        .id = "blocked",
        .owner = 3,
        .precondition = alwaysFail,
    });
    try std.testing.expectEqual(Status.failed, scheduler.status(blocked).?);
}

test "sequence, parallel, dependency, and conflict policies" {
    var scheduler = Scheduler.init(std.testing.allocator);
    defer scheduler.deinit();

    const sequence = try scheduler.submitSequence(1, "routine", &.{
        .{ .id = "a", .owner = 1, .duration_ticks = 1 },
        .{ .id = "b", .owner = 1, .duration_ticks = 1 },
    });
    scheduler.tick(1);
    try std.testing.expectEqual(Status.running, scheduler.status(sequence).?);
    scheduler.tick(1);
    try std.testing.expectEqual(Status.completed, scheduler.status(sequence).?);

    const parallel = try scheduler.submitParallel(1, "both", &.{
        .{ .id = "left", .owner = 1, .duration_ticks = 2 },
        .{ .id = "right", .owner = 1, .duration_ticks = 1 },
    });
    scheduler.tick(2);
    try std.testing.expectEqual(Status.completed, scheduler.status(parallel).?);

    const first = try scheduler.submit(.{ .id = "first", .owner = 4, .duration_ticks = 2 });
    const second = try scheduler.submit(.{
        .id = "second",
        .owner = 4,
        .duration_ticks = 1,
        .depends_on = &.{first},
    });
    try std.testing.expectEqual(Status.pending, scheduler.status(second).?);
    scheduler.tick(2);
    try std.testing.expectEqual(Status.completed, scheduler.status(first).?);
    try std.testing.expectEqual(Status.running, scheduler.status(second).?);

    const busy = try scheduler.submit(.{
        .id = "busy",
        .owner = 5,
        .duration_ticks = 4,
        .conflict_group = 1,
    });
    const rejected = try scheduler.submit(.{
        .id = "reject",
        .owner = 5,
        .duration_ticks = 1,
        .conflict_group = 1,
        .conflict_policy = .reject,
    });
    try std.testing.expectEqual(Status.failed, scheduler.status(rejected).?);

    const queued = try scheduler.submit(.{
        .id = "queued",
        .owner = 5,
        .duration_ticks = 1,
        .conflict_group = 1,
        .conflict_policy = .queue,
    });
    try std.testing.expectEqual(Status.pending, scheduler.status(queued).?);
    scheduler.tick(4);
    try std.testing.expectEqual(Status.completed, scheduler.status(busy).?);
    try std.testing.expectEqual(Status.running, scheduler.status(queued).?);

    const current = try scheduler.submit(.{
        .id = "current",
        .owner = 6,
        .duration_ticks = 3,
        .conflict_group = 2,
    });
    const replacement = try scheduler.submit(.{
        .id = "replacement",
        .owner = 6,
        .duration_ticks = 1,
        .conflict_group = 2,
        .conflict_policy = .interrupt,
    });
        try std.testing.expectEqual(Status.cancelled, scheduler.status(current).?);
        try std.testing.expectEqual(Status.running, scheduler.status(replacement).?);
    }

test "depend parks a running action and composite children honor conflicts" {
    var scheduler = Scheduler.init(std.testing.allocator);
    defer scheduler.deinit();

    const gate = try scheduler.submit(.{ .id = "gate", .owner = 1, .duration_ticks = 2 });
    const waiter = try scheduler.submit(.{ .id = "waiter", .owner = 1, .duration_ticks = 2 });
    try std.testing.expectEqual(Status.running, scheduler.status(waiter).?);
    try scheduler.depend(waiter, gate);
    try std.testing.expectEqual(Status.pending, scheduler.status(waiter).?);
    scheduler.tick(2);
    try std.testing.expectEqual(Status.completed, scheduler.status(gate).?);
    try std.testing.expectEqual(Status.running, scheduler.status(waiter).?);

    const instant = try scheduler.submit(.{ .id = "instant", .owner = 1, .duration_ticks = 0 });
    try std.testing.expectEqual(Status.completed, scheduler.status(instant).?);
    try std.testing.expectError(error.InvalidState, scheduler.depend(instant, gate));

    const busy = try scheduler.submit(.{
        .id = "busy",
        .owner = 2,
        .duration_ticks = 3,
        .conflict_group = 1,
    });
    const sequence = try scheduler.submitSequence(2, "routine", &.{
        .{
            .id = "step",
            .owner = 2,
            .duration_ticks = 1,
            .conflict_group = 1,
            .conflict_policy = .reject,
        },
    });
    try std.testing.expectEqual(Status.failed, scheduler.status(sequence).?);
    try std.testing.expectEqual(Status.running, scheduler.status(busy).?);

    const queued_parent = try scheduler.submitSequence(2, "queued-routine", &.{
        .{
            .id = "queued-step",
            .owner = 2,
            .duration_ticks = 1,
            .conflict_group = 1,
            .conflict_policy = .queue,
        },
    });
    try std.testing.expectEqual(Status.running, scheduler.status(queued_parent).?);
    scheduler.tick(3);
    try std.testing.expectEqual(Status.completed, scheduler.status(busy).?);
    try std.testing.expectEqual(Status.running, scheduler.status(queued_parent).?);
    scheduler.tick(1);
    try std.testing.expectEqual(Status.completed, scheduler.status(queued_parent).?);

    const parallel_busy = try scheduler.submit(.{
        .id = "parallel-busy",
        .owner = 3,
        .duration_ticks = 2,
        .conflict_group = 4,
    });
    const parallel = try scheduler.submitParallel(3, "both", &.{
        .{
            .id = "left",
            .owner = 3,
            .duration_ticks = 1,
            .conflict_group = 4,
            .conflict_policy = .queue,
        },
        .{ .id = "right", .owner = 3, .duration_ticks = 1 },
    });
    try std.testing.expectEqual(Status.running, scheduler.status(parallel).?);
    scheduler.tick(2);
    try std.testing.expectEqual(Status.completed, scheduler.status(parallel_busy).?);
    scheduler.tick(1);
    try std.testing.expectEqual(Status.completed, scheduler.status(parallel).?);
}

test "invalid composite dependency leaves the scheduler reusable" {
    var scheduler = Scheduler.init(std.testing.allocator);
    defer scheduler.deinit();
    const missing = Handle{ .index = 9, .generation = 1 };
    try std.testing.expectError(error.UnknownAction, scheduler.submitSequence(1, "routine", &.{
        .{ .id = "step", .owner = 1, .duration_ticks = 1, .depends_on = &.{missing} },
    }));
    const recovered = try scheduler.submit(.{ .id = "recovered", .owner = 1, .duration_ticks = 1 });
    scheduler.tick(1);
    try std.testing.expectEqual(Status.completed, scheduler.status(recovered).?);
}

test "self dependency, cycles, and queued actions waiting on a dependency" {
    var scheduler = Scheduler.init(std.testing.allocator);
    defer scheduler.deinit();

    const looping = try scheduler.submit(.{ .id = "loop", .owner = 1, .duration_ticks = 3 });
    try std.testing.expectError(error.InvalidState, scheduler.depend(looping, looping));
    try std.testing.expectEqual(Status.running, scheduler.status(looping).?);

    const first = try scheduler.submit(.{ .id = "first", .owner = 2, .duration_ticks = 2 });
    const second = try scheduler.submit(.{
        .id = "second",
        .owner = 2,
        .duration_ticks = 2,
        .depends_on = &.{first},
    });
    try std.testing.expectError(error.InvalidState, scheduler.depend(first, second));

    const gate = try scheduler.submit(.{ .id = "gate", .owner = 3, .duration_ticks = 4 });
    const blocker = try scheduler.submit(.{
        .id = "blocker",
        .owner = 3,
        .duration_ticks = 2,
        .conflict_group = 1,
    });
    const queued = try scheduler.submit(.{
        .id = "queued",
        .owner = 3,
        .duration_ticks = 1,
        .conflict_group = 1,
        .conflict_policy = .queue,
    });
    try scheduler.depend(queued, gate);
    scheduler.tick(2);
    try std.testing.expectEqual(Status.completed, scheduler.status(blocker).?);
    try std.testing.expectEqual(Status.pending, scheduler.status(queued).?);
    const rival = try scheduler.submit(.{
        .id = "rival",
        .owner = 3,
        .duration_ticks = 1,
        .conflict_group = 1,
        .conflict_policy = .reject,
    });
    try std.testing.expectEqual(Status.failed, scheduler.status(rival).?);
    scheduler.tick(2);
    try std.testing.expectEqual(Status.running, scheduler.status(queued).?);
}
