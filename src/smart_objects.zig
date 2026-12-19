//! Smart objects expose reservable use slots.
//!
//! The use flow is find, validate, reserve, move, use, and release. Cancelling
//! releases the reservation. Navigation and animation stay optional: a slot
//! stores a destination and an animation id, and the caller performs the move.

const std = @import("std");
const math = @import("math");
const conditions = @import("conditions");
const reservations = @import("reservations");

/// One use position on a smart object.
pub const Slot = struct {
    /// Position relative to the object origin, in world units.
    position: math.Vec3,
    capacity: u32 = 1,
    condition: ?conditions.Condition = null,
    interactions: []const []const u8 = &.{},
    animation_id: ?[]const u8 = null,
    /// Desired facing direction. The zero vector means unspecified.
    orientation: math.Vec3 = .{ 0, 0, 1 },
};

/// Object definition borrowed by `World.add`.
pub const Object = struct {
    id: []const u8,
    origin: math.Vec3 = .{ 0, 0, 0 },
    slots: []const Slot,
};

/// Handle of an object stored in a world.
pub const ObjectHandle = struct {
    index: u32,
    generation: u32,
};

/// Reservation state of one slot.
pub const SlotState = enum {
    free,
    partial,
    full,
};

/// A slot that an actor can reserve.
pub const Found = struct {
    object: ObjectHandle,
    slot: u32,
    position: math.Vec3,
    orientation: math.Vec3,
    animation_id: ?[]const u8,
    distance: f32,
};

/// Errors returned by smart-object operations.
pub const Error = error{
    EmptyId,
    EmptySlots,
    UnknownObject,
    UnknownSlot,
    ConditionFailed,
    OutOfMemory,
} || reservations.Error;

const StoredSlot = struct {
    spec: Slot,
    resource: reservations.ResourceId,
};

const StoredObject = struct {
    generation: u32 = 1,
    occupied: bool = false,
    id: []u8 = &.{},
    origin: math.Vec3 = .{ 0, 0, 0 },
    slots: []StoredSlot = &.{},
};

/// Owned smart-object world with its own reservation table.
pub const World = struct {
    allocator: std.mem.Allocator,
    reservations: reservations.Table,
    objects: std.ArrayList(StoredObject) = .empty,
    next_resource: reservations.ResourceId = 1,

    /// Creates an empty world.
    pub fn init(allocator: std.mem.Allocator) World {
        return .{
            .allocator = allocator,
            .reservations = reservations.Table.init(allocator),
        };
    }

    /// Releases objects and reservations.
    pub fn deinit(self: *World) void {
        for (self.objects.items) |*object| self.freeObject(object);
        self.objects.deinit(self.allocator);
        self.reservations.deinit();
        self.* = undefined;
    }

    /// Adds `object` and defines one reservation resource per slot.
    ///
    /// Interaction ids and animation ids are copied. Conditions stay borrowed
    /// and must outlive the world.
    pub fn add(self: *World, object: Object) Error!ObjectHandle {
        if (object.id.len == 0) return error.EmptyId;
        if (object.slots.len == 0) return error.EmptySlots;
        for (object.slots) |slot| {
            if (slot.capacity == 0) return error.InvalidCapacity;
        }
        const id = try self.allocator.dupe(u8, object.id);
        errdefer self.allocator.free(id);
        const slots = try self.allocator.alloc(StoredSlot, object.slots.len);
        var copied: usize = 0;
        var defined: usize = 0;
        errdefer {
            self.releasePartial(slots[0..copied], defined);
            self.allocator.free(slots);
        }
        for (object.slots, 0..) |slot, i| {
            slots[i] = .{ .spec = try self.copySlot(slot), .resource = 0 };
            copied += 1;
            const resource = self.next_resource;
            self.next_resource += 1;
            try self.reservations.define(resource, slot.capacity);
            slots[i].resource = resource;
            defined += 1;
        }
        const handle = try self.allocObject();
        var stored = &self.objects.items[handle.index];
        stored.occupied = true;
        stored.id = id;
        stored.origin = object.origin;
        stored.slots = slots;
        return handle;
    }

    /// Finds the nearest slot that still has capacity and passes its condition.
    pub fn find(
        self: *const World,
        actor_position: math.Vec3,
        max_distance: f32,
        context: ?*const conditions.Context,
    ) ?Found {
        var best: ?Found = null;
        for (self.objects.items, 0..) |object, object_index| {
            if (!object.occupied) continue;
            for (object.slots, 0..) |slot, slot_index| {
                if (self.reservations.remaining(slot.resource) == 0) continue;
                if (slot.spec.condition) |condition| {
                    const eval_context = context orelse continue;
                    if (!conditions.evaluate(condition, eval_context)) continue;
                }
                const position = math.add3(object.origin, slot.spec.position);
                const distance = math.length3(math.sub3(position, actor_position));
                if (!(distance <= max_distance)) continue;
                const candidate = Found{
                    .object = .{ .index = @intCast(object_index), .generation = object.generation },
                    .slot = @intCast(slot_index),
                    .position = position,
                    .orientation = slot.spec.orientation,
                    .animation_id = slot.spec.animation_id,
                    .distance = distance,
                };
                if (best == null or candidate.distance < best.?.distance or
                    (candidate.distance == best.?.distance and candidate.object.index < best.?.object.index))
                {
                    best = candidate;
                }
            }
        }
        return best;
    }

    /// Validates the slot condition and reserves capacity for `owner`.
    pub fn reserve(
        self: *World,
        object: ObjectHandle,
        slot_index: u32,
        owner: reservations.OwnerId,
        duration_ticks: ?u32,
        context: ?*const conditions.Context,
    ) Error!reservations.Handle {
        const slot = try self.slotConst(object, slot_index);
        if (slot.spec.condition) |condition| {
            const eval_context = context orelse return error.ConditionFailed;
            if (!conditions.evaluate(condition, eval_context)) return error.ConditionFailed;
        }
        return self.reservations.acquire(.{
            .resource = slot.resource,
            .owner = owner,
            .duration_ticks = duration_ticks,
        });
    }

    /// Releases a reservation. Stale handles return false.
    pub fn release(self: *World, handle: reservations.Handle) bool {
        return self.reservations.release(handle);
    }

    /// Cancels every reservation owned by `owner`.
    pub fn cancelOwner(self: *World, owner: reservations.OwnerId) usize {
        return self.reservations.cancelOwner(owner);
    }

    /// Advances reservation expiry.
    pub fn tick(self: *World, ticks: u32) void {
        self.reservations.tick(ticks);
    }

    /// Current reservation state of a slot.
    pub fn slotState(self: *const World, object: ObjectHandle, slot_index: u32) Error!SlotState {
        const slot = try self.slotConst(object, slot_index);
        const remaining = self.reservations.remaining(slot.resource);
        const capacity = self.reservations.capacity(slot.resource);
        if (remaining == capacity) return .free;
        if (remaining == 0) return .full;
        return .partial;
    }

    /// World position of a slot.
    pub fn slotPosition(self: *const World, object: ObjectHandle, slot_index: u32) Error!math.Vec3 {
        const stored = self.objectConst(object) orelse return error.UnknownObject;
        const slot = try self.slotConst(object, slot_index);
        return math.add3(stored.origin, slot.spec.position);
    }

    /// Interaction ids declared by a slot. The slices stay valid until the world is deinitialized.
    pub fn slotInteractions(self: *const World, object: ObjectHandle, slot_index: u32) Error![]const []const u8 {
        const slot = try self.slotConst(object, slot_index);
        return slot.spec.interactions;
    }

    fn copySlot(self: *World, slot: Slot) Error!Slot {
        const interactions = try self.allocator.alloc([]const u8, slot.interactions.len);
        var copied: usize = 0;
        errdefer {
            for (interactions[0..copied]) |id| self.allocator.free(id);
            self.allocator.free(interactions);
        }
        for (slot.interactions, 0..) |id, i| {
            interactions[i] = try self.allocator.dupe(u8, id);
            copied += 1;
        }
        const animation_id = if (slot.animation_id) |id| try self.allocator.dupe(u8, id) else null;
        var stored = slot;
        stored.interactions = interactions;
        stored.animation_id = animation_id;
        return stored;
    }

    fn releasePartial(self: *World, slots: []StoredSlot, defined: usize) void {
        for (slots, 0..) |slot, i| {
            self.freeSlotSpec(slot.spec);
            if (i < defined) self.reservations.remove(slot.resource) catch {};
        }
    }

    fn freeSlotSpec(self: *World, slot: Slot) void {
        for (slot.interactions) |id| self.allocator.free(id);
        self.allocator.free(slot.interactions);
        if (slot.animation_id) |id| self.allocator.free(id);
    }

    fn allocObject(self: *World) Error!ObjectHandle {
        for (self.objects.items, 0..) |object, i| {
            if (!object.occupied) return .{ .index = @intCast(i), .generation = object.generation };
        }
        const index: u32 = @intCast(self.objects.items.len);
        try self.objects.append(self.allocator, .{});
        return .{ .index = index, .generation = 1 };
    }

    fn objectConst(self: *const World, handle: ObjectHandle) ?*const StoredObject {
        if (handle.index >= self.objects.items.len) return null;
        const object = &self.objects.items[handle.index];
        if (!object.occupied or object.generation != handle.generation) return null;
        return object;
    }

    fn slotConst(self: *const World, object: ObjectHandle, slot_index: u32) Error!StoredSlot {
        const stored = self.objectConst(object) orelse return error.UnknownObject;
        if (slot_index >= stored.slots.len) return error.UnknownSlot;
        return stored.slots[slot_index];
    }

    fn freeObject(self: *World, object: *StoredObject) void {
        if (object.id.len != 0) self.allocator.free(object.id);
        for (object.slots) |slot| self.freeSlotSpec(slot.spec);
        if (object.slots.len != 0) self.allocator.free(object.slots);
        object.* = .{};
    }
};

test "sofa slots can be found, reserved, and released" {
    var world = World.init(std.testing.allocator);
    defer world.deinit();
    const sofa = try world.add(.{
        .id = "sofa",
        .slots = &.{
            .{ .position = .{ -1, 0, 0 }, .interactions = &.{"sit"} },
            .{ .position = .{ 0, 0, 0 }, .interactions = &.{"sit"} },
            .{ .position = .{ 1, 0, 0 }, .interactions = &.{"sit"} },
        },
    });

    const found = world.find(.{ 0, 0, 0 }, 2, null).?;
    try std.testing.expectEqual(@as(u32, 1), found.slot);
    const reservation = try world.reserve(sofa, found.slot, 7, 30, null);
    try std.testing.expectEqual(SlotState.full, try world.slotState(sofa, found.slot));
    try std.testing.expect(world.release(reservation));
    try std.testing.expectEqual(SlotState.free, try world.slotState(sofa, found.slot));

    const held = try world.reserve(sofa, 0, 3, null, null);
    try std.testing.expectEqual(@as(usize, 1), world.cancelOwner(3));
    try std.testing.expect(!world.reservations.isValid(held));
}

test "slot ids are copied and a failed add leaves no reservation" {
    var world = World.init(std.testing.allocator);
    defer world.deinit();

    var sit = [_]u8{ 's', 'i', 't' };
    var animation = [_]u8{ 's', 'i', 't', '_', 'd', 'o', 'w', 'n' };
    const interactions = [_][]const u8{sit[0..]};
    const sofa = try world.add(.{
        .id = "sofa",
        .slots = &.{
            .{ .position = .{ 0, 0, 0 }, .interactions = &interactions, .animation_id = animation[0..] },
        },
    });
    sit[0] = 'X';
    animation[0] = 'X';
    const stored = try world.slotInteractions(sofa, 0);
    try std.testing.expectEqualStrings("sit", stored[0]);
    const found = world.find(.{ 0, 0, 0 }, 2, null).?;
    try std.testing.expectEqualStrings("sit_down", found.animation_id.?);

    try std.testing.expectError(error.InvalidCapacity, world.add(.{
        .id = "broken",
        .slots = &.{
            .{ .position = .{ 1, 0, 0 }, .capacity = 1 },
            .{ .position = .{ 2, 0, 0 }, .capacity = 0 },
        },
    }));
    try std.testing.expectEqual(@as(u32, 1), world.reservations.capacity(1));
    try std.testing.expectEqual(@as(u32, 0), world.reservations.capacity(2));
    const chair = try world.add(.{
        .id = "chair",
        .slots = &.{.{ .position = .{ 3, 0, 0 } }},
    });
    try std.testing.expectEqual(SlotState.free, try world.slotState(chair, 0));
}
