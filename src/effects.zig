//! Persistent and temporary effects that change attributes.
//!
//! An effect applies one Foundation modifier. Removing the effect removes that
//! modifier. Timed effects expire through `tick`.

const std = @import("std");
const modifiers = @import("modifiers");
const attributes = @import("attributes");

/// Handle identifying one live effect.
pub const Handle = struct {
    index: u32,
    generation: u32,
};

/// Effect applied to one attribute.
pub const Effect = struct {
    id: []const u8,
    attribute: []const u8,
    operation: modifiers.Operation,
    priority: i32 = 0,
    /// Remaining lifetime in ticks. `null` means the effect stays until removed.
    duration_ticks: ?u32 = null,
};

/// Errors returned by the effect board.
pub const Error = error{
    EmptyId,
    UnknownAttribute,
    OutOfMemory,
};

const Slot = struct {
    generation: u32 = 1,
    occupied: bool = false,
    id: []u8 = &.{},
    attribute: []u8 = &.{},
    set: ?*attributes.AttributeSet = null,
    modifier: modifiers.Handle = .{ .index = 0, .generation = 0 },
    source: u64 = 0,
    remaining: ?u32 = null,
};

/// Owned effect board. The attribute set stays owned by the caller.
///
/// Each effect remembers the attribute set it changed. Those sets must outlive the board.
pub const Board = struct {
    allocator: std.mem.Allocator,
    slots: std.ArrayList(Slot) = .empty,
    next_source: u64 = 1,
    set: ?*attributes.AttributeSet = null,

    /// Creates an empty board.
    pub fn init(allocator: std.mem.Allocator) Board {
        return .{ .allocator = allocator };
    }

    /// Binds the attribute set used by plugins. `apply` records the set on each effect.
    pub fn bind(self: *Board, set: *attributes.AttributeSet) void {
        self.set = set;
    }

    /// Removes every live effect that belongs to `set`.
    pub fn clear(self: *Board, set: *attributes.AttributeSet) void {
        for (self.slots.items) |*slot| {
            if (!slot.occupied or slot.set != set) continue;
            _ = set.removeModifier(slot.attribute, slot.modifier) catch false;
            self.retire(slot);
        }
    }

    /// Releases effect records and removes every live modifier from its attribute set.
    pub fn deinit(self: *Board) void {
        for (self.slots.items) |*slot| {
            if (!slot.occupied) continue;
            if (slot.set) |set| _ = set.removeModifier(slot.attribute, slot.modifier) catch false;
            self.retire(slot);
        }
        for (self.slots.items) |*slot| self.freeNames(slot);
        self.slots.deinit(self.allocator);
        self.* = undefined;
    }

    /// Applies `effect` to `set` and returns a handle.
    pub fn apply(self: *Board, set: *attributes.AttributeSet, effect: Effect) Error!Handle {
        if (effect.id.len == 0 or effect.attribute.len == 0) return error.EmptyId;
        self.set = set;
        const source = self.next_source;
        self.next_source += 1;
        const modifier = set.addModifier(effect.attribute, .{
            .operation = effect.operation,
            .priority = effect.priority,
            .source = source,
            .duration_ticks = effect.duration_ticks,
        }) catch |err| switch (err) {
            error.UnknownAttribute => return error.UnknownAttribute,
            error.EmptyId, error.DuplicateAttribute => return error.UnknownAttribute,
            error.OutOfMemory => return error.OutOfMemory,
        };
        errdefer _ = set.removeModifier(effect.attribute, modifier) catch false;
        const id = try self.allocator.dupe(u8, effect.id);
        errdefer self.allocator.free(id);
        const attribute = try self.allocator.dupe(u8, effect.attribute);
        errdefer self.allocator.free(attribute);
        const handle = try self.alloc();
        var slot = &self.slots.items[handle.index];
        slot.occupied = true;
        slot.id = id;
        slot.attribute = attribute;
        slot.set = set;
        slot.modifier = modifier;
        slot.source = source;
        slot.remaining = effect.duration_ticks;
        return handle;
    }

    /// Removes a live effect and its modifier.
    pub fn remove(self: *Board, set: *attributes.AttributeSet, handle: Handle) bool {
        const slot = self.slotMut(handle) orelse return false;
        if (slot.set != set) return false;
        _ = set.removeModifier(slot.attribute, slot.modifier) catch false;
        self.retire(slot);
        return true;
    }

    /// Advances timed effects on `set` and drops those whose modifiers have expired.
    /// `ticks = 0` still reconciles effects whose modifiers were removed elsewhere.
    pub fn tick(self: *Board, set: *attributes.AttributeSet, ticks: u32) void {
        set.tick(ticks);
        for (self.slots.items) |*slot| {
            if (!slot.occupied or slot.set != set) continue;
            const live = set.hasModifier(slot.attribute, slot.modifier) catch false;
            if (!live) {
                self.retire(slot);
                continue;
            }
            if (ticks == 0) continue;
            const remaining = slot.remaining orelse continue;
            if (remaining <= ticks) {
                _ = set.removeSource(slot.attribute, slot.source) catch 0;
                self.retire(slot);
            } else {
                slot.remaining = remaining - ticks;
            }
        }
    }

    /// True when `handle` still refers to a live effect.
    pub fn isValid(self: *const Board, handle: Handle) bool {
        return self.slotConst(handle) != null;
    }

    fn alloc(self: *Board) Error!Handle {
        for (self.slots.items, 0..) |slot, i| {
            if (!slot.occupied) return .{ .index = @intCast(i), .generation = slot.generation };
        }
        const index: u32 = @intCast(self.slots.items.len);
        try self.slots.append(self.allocator, .{});
        return .{ .index = index, .generation = 1 };
    }

    fn retire(self: *Board, slot: *Slot) void {
        self.freeNames(slot);
        slot.occupied = false;
        slot.generation +%= 1;
        if (slot.generation == 0) slot.generation = 1;
        slot.set = null;
        slot.modifier = .{ .index = 0, .generation = 0 };
        slot.source = 0;
        slot.remaining = null;
    }

    fn freeNames(self: *Board, slot: *Slot) void {
        if (slot.id.len != 0) self.allocator.free(slot.id);
        if (slot.attribute.len != 0) self.allocator.free(slot.attribute);
        slot.id = &.{};
        slot.attribute = &.{};
    }

    fn slotConst(self: *const Board, handle: Handle) ?*const Slot {
        if (handle.index >= self.slots.items.len) return null;
        const slot = &self.slots.items[handle.index];
        if (!slot.occupied or slot.generation != handle.generation) return null;
        return slot;
    }

    fn slotMut(self: *Board, handle: Handle) ?*Slot {
        if (handle.index >= self.slots.items.len) return null;
        const slot = &self.slots.items[handle.index];
        if (!slot.occupied or slot.generation != handle.generation) return null;
        return slot;
    }
};

test "temporary effect changes an attribute and then expires" {
    var set = attributes.AttributeSet.init(std.testing.allocator);
    defer set.deinit();
    try set.define("speed", 4);

    var board = Board.init(std.testing.allocator);
    defer board.deinit();
    const haste = try board.apply(&set, .{
        .id = "haste",
        .attribute = "speed",
        .operation = .{ .add = 2 },
        .duration_ticks = 2,
    });
    try std.testing.expectEqual(@as(f32, 6), try set.value("speed"));
    board.tick(&set, 2);
    try std.testing.expect(!board.isValid(haste));
    try std.testing.expectEqual(@as(f32, 4), try set.value("speed"));

    const steady = try board.apply(&set, .{
        .id = "steady",
        .attribute = "speed",
        .operation = .{ .multiply = 2 },
    });
    try std.testing.expectEqual(@as(f32, 8), try set.value("speed"));
    try std.testing.expect(board.remove(&set, steady));
    try std.testing.expectEqual(@as(f32, 4), try set.value("speed"));
}

test "deinit removes modifiers left on the bound attribute set" {
    var set = attributes.AttributeSet.init(std.testing.allocator);
    defer set.deinit();
    try set.define("speed", 4);

    var board = Board.init(std.testing.allocator);
    _ = try board.apply(&set, .{
        .id = "haste",
        .attribute = "speed",
        .operation = .{ .add = 2 },
    });
    try std.testing.expectEqual(@as(f32, 6), try set.value("speed"));
    board.clear(&set);
    try std.testing.expectEqual(@as(f32, 4), try set.value("speed"));

    _ = try board.apply(&set, .{
        .id = "haste",
        .attribute = "speed",
        .operation = .{ .add = 2 },
    });
    board.deinit();
    try std.testing.expectEqual(@as(f32, 4), try set.value("speed"));
}

test "effects stay attached to the attribute set that received them" {
    var first = attributes.AttributeSet.init(std.testing.allocator);
    defer first.deinit();
    var second = attributes.AttributeSet.init(std.testing.allocator);
    defer second.deinit();
    try first.define("speed", 4);
    try second.define("speed", 4);

    var board = Board.init(std.testing.allocator);
    _ = try board.apply(&first, .{ .id = "first", .attribute = "speed", .operation = .{ .add = 1 } });
    const second_effect = try board.apply(&second, .{
        .id = "second",
        .attribute = "speed",
        .operation = .{ .add = 2 },
        .duration_ticks = 2,
    });
    try std.testing.expectEqual(@as(f32, 5), try first.value("speed"));
    try std.testing.expectEqual(@as(f32, 6), try second.value("speed"));

    first.tick(2);
    board.tick(&first, 0);
    try std.testing.expectEqual(@as(f32, 5), try first.value("speed"));
    try std.testing.expect(board.isValid(second_effect));

    second.tick(2);
    board.tick(&second, 0);
    try std.testing.expect(!board.isValid(second_effect));
    try std.testing.expectEqual(@as(f32, 4), try second.value("speed"));

    board.deinit();
    try std.testing.expectEqual(@as(f32, 4), try first.value("speed"));
    try std.testing.expectEqual(@as(f32, 4), try second.value("speed"));
}
