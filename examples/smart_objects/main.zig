//! Smart Objects example: find a sofa slot, reserve it, then release it.
const std = @import("std");
const smart_objects = @import("smart_objects");

pub fn main() !void {
    var gpa = std.heap.DebugAllocator(.{}){};
    defer _ = gpa.deinit();

    var world = smart_objects.World.init(gpa.allocator());
    defer world.deinit();
    const sofa = try world.add(.{
        .id = "sofa",
        .slots = &.{
            .{ .position = .{ -1, 0, 0 }, .interactions = &.{"sit"}, .animation_id = "sit" },
            .{ .position = .{ 0, 0, 0 }, .interactions = &.{"sit"}, .animation_id = "sit" },
            .{ .position = .{ 1, 0, 0 }, .interactions = &.{"sit"}, .animation_id = "sit" },
        },
    });

    const found = world.find(.{ 0.2, 0, 0 }, 2, null) orelse return error.NoSlot;
    const reservation = try world.reserve(sofa, found.slot, 1, 30, null);
    const reserved = try world.slotState(sofa, found.slot);
    _ = world.release(reservation);
    const released = try world.slotState(sofa, found.slot);

    std.debug.print("slot={d} reserved={s} released={s}\n", .{
        found.slot,
        @tagName(reserved),
        @tagName(released),
    });
}
