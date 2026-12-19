//! Game-defined numeric attributes backed by Foundation modifiers.
//!
//! The game chooses attribute names and base values. Evaluation uses the
//! modifier order from Foundation. Effects may add modifiers later.

const std = @import("std");
const modifiers = @import("modifiers");

/// Errors returned by attribute operations.
pub const Error = error{
    EmptyId,
    UnknownAttribute,
    DuplicateAttribute,
    OutOfMemory,
};

const Entry = struct {
    name: []u8,
    value: modifiers.Value,
};

/// Owned set of named attributes.
pub const AttributeSet = struct {
    allocator: std.mem.Allocator,
    entries: std.ArrayList(Entry) = .empty,

    /// Creates an empty set.
    pub fn init(allocator: std.mem.Allocator) AttributeSet {
        return .{ .allocator = allocator };
    }

    /// Releases attribute names and modifier storage.
    pub fn deinit(self: *AttributeSet) void {
        for (self.entries.items) |*entry| {
            entry.value.deinit();
            self.allocator.free(entry.name);
        }
        self.entries.deinit(self.allocator);
        self.* = undefined;
    }

    /// Defines a new attribute. Names are chosen by the game.
    pub fn define(self: *AttributeSet, id: []const u8, base_value: f32) Error!void {
        if (id.len == 0) return error.EmptyId;
        if (self.indexOf(id) != null) return error.DuplicateAttribute;
        const name = try self.allocator.dupe(u8, id);
        errdefer self.allocator.free(name);
        try self.entries.append(self.allocator, .{
            .name = name,
            .value = modifiers.Value.init(self.allocator, base_value),
        });
    }

    /// Replaces the unmodified base.
    pub fn setBase(self: *AttributeSet, id: []const u8, base_value: f32) Error!void {
        const entry = self.entryMut(id) orelse return error.UnknownAttribute;
        entry.value.setBase(base_value);
    }

    /// Returns the unmodified base.
    pub fn base(self: *const AttributeSet, id: []const u8) Error!f32 {
        const entry = self.entryConst(id) orelse return error.UnknownAttribute;
        return entry.value.base;
    }

    /// Evaluates the attribute after its modifiers.
    pub fn value(self: *AttributeSet, id: []const u8) Error!f32 {
        const entry = self.entryMut(id) orelse return error.UnknownAttribute;
        return entry.value.evaluate();
    }

    /// Adds a Foundation modifier to `id`.
    pub fn addModifier(self: *AttributeSet, id: []const u8, spec: modifiers.Spec) Error!modifiers.Handle {
        const entry = self.entryMut(id) orelse return error.UnknownAttribute;
        return entry.value.add(spec);
    }

    /// True when `handle` still refers to a live modifier on `id`.
    pub fn hasModifier(self: *const AttributeSet, id: []const u8, handle: modifiers.Handle) Error!bool {
        const entry = self.entryConst(id) orelse return error.UnknownAttribute;
        return entry.value.isValid(handle);
    }

    /// Removes a modifier handle from `id`.
    pub fn removeModifier(self: *AttributeSet, id: []const u8, handle: modifiers.Handle) Error!bool {
        const entry = self.entryMut(id) orelse return error.UnknownAttribute;
        return entry.value.remove(handle);
    }

    /// Removes every modifier on `id` whose source matches.
    pub fn removeSource(self: *AttributeSet, id: []const u8, source: u64) Error!usize {
        const entry = self.entryMut(id) orelse return error.UnknownAttribute;
        return entry.value.removeSource(source);
    }

    /// Advances timed modifiers on every attribute.
    pub fn tick(self: *AttributeSet, ticks: u32) void {
        for (self.entries.items) |*entry| entry.value.tick(ticks);
    }

    /// Number of defined attributes.
    pub fn count(self: *const AttributeSet) usize {
        return self.entries.items.len;
    }

    fn indexOf(self: *const AttributeSet, id: []const u8) ?usize {
        for (self.entries.items, 0..) |entry, i| {
            if (std.mem.eql(u8, entry.name, id)) return i;
        }
        return null;
    }

    fn entryConst(self: *const AttributeSet, id: []const u8) ?*const Entry {
        const index = self.indexOf(id) orelse return null;
        return &self.entries.items[index];
    }

    fn entryMut(self: *AttributeSet, id: []const u8) ?*Entry {
        const index = self.indexOf(id) orelse return null;
        return &self.entries.items[index];
    }
};

test "game-defined attributes evaluate foundation modifiers" {
    var attributes = AttributeSet.init(std.testing.allocator);
    defer attributes.deinit();
    try attributes.define("health", 100);
    try attributes.define("speed", 5);
    _ = try attributes.addModifier("speed", .{ .operation = .{ .multiply = 1.5 } });
    try std.testing.expectApproxEqAbs(@as(f32, 7.5), try attributes.value("speed"), 1e-5);
    try std.testing.expectEqual(@as(f32, 100), try attributes.value("health"));
    try attributes.setBase("health", 80);
    try std.testing.expectEqual(@as(f32, 80), try attributes.base("health"));
    const boost = try attributes.addModifier("health", .{ .operation = .{ .add = 5 } });
    try std.testing.expect(try attributes.hasModifier("health", boost));
    try std.testing.expect(try attributes.removeModifier("health", boost));
    try std.testing.expect(!try attributes.hasModifier("health", boost));
}
