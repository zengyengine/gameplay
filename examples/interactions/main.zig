//! Interactions example: discover by priority, reject distance, then cancel a hold.
const std = @import("std");
const interactions = @import("interactions");

const Scene = struct {
    distances: [2]f32 = .{ 1.0, 4.0 },
};

fn distanceTo(context: ?*const anyopaque, target: u64) ?f32 {
    const scene: *const Scene = @ptrCast(@alignCast(context.?));
    if (target == 0 or target > scene.distances.len) return null;
    return scene.distances[target - 1];
}

pub fn main() !void {
    var gpa = std.heap.DebugAllocator(.{}){};
    defer _ = gpa.deinit();

    var system = interactions.System.init(gpa.allocator());
    defer system.deinit();
    try system.register(1, .{ .id = "open", .priority = 10, .max_distance = 2.5, .duration_ticks = 0 });
    try system.register(2, .{ .id = "sit", .priority = 1, .max_distance = 2.5, .duration_ticks = 3 });

    var scene = Scene{};
    const query = interactions.Query{ .actor = 7, .distance = distanceTo, .context = &scene };
    const found = try system.discover(gpa.allocator(), query);
    defer gpa.allocator().free(found);

    const opened = try system.begin(7, 1, "open", query);
    const sit_reason = system.availability(2, "sit", query);
    scene.distances[1] = 1.5;
    const sit = try system.begin(7, 2, "sit", query);
    system.tick(1);
    _ = system.cancel(sit);

    if (found[0].reason != .available or sit_reason != .too_far or system.status(opened) != .completed) {
        return error.UnexpectedInteractions;
    }
    std.debug.print("best={s} sit={s} cancelled={s}\n", .{
        found[0].id,
        @tagName(sit_reason),
        @tagName(system.status(sit).?),
    });
}
