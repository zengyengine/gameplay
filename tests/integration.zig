//! Integration coverage for the Gameplay 0.1 use flow.
const std = @import("std");
const actions = @import("actions");
const interactions = @import("interactions");
const smart_objects = @import("smart_objects");
const attributes = @import("attributes");
const effects = @import("effects");
const integrations = @import("integrations");

const Scene = struct {
    position: [3]f32,
    world: *smart_objects.World,
    sofa: smart_objects.ObjectHandle,
};

fn distanceTo(context: ?*const anyopaque, target: u64) ?f32 {
    const scene: *const Scene = @ptrCast(@alignCast(context.?));
    const slot = scene.world.slotPosition(scene.sofa, @intCast(target)) catch return null;
    const dx = scene.position[0] - slot[0];
    const dz = scene.position[2] - slot[2];
    return @sqrt(dx * dx + dz * dz);
}

test "npc finds a slot, reserves, interacts, and cancel releases" {
    const allocator = std.testing.allocator;
    var world = smart_objects.World.init(allocator);
    defer world.deinit();
    const sofa = try world.add(.{
        .id = "sofa",
        .slots = &.{
            .{ .position = .{ -1, 0, 0 }, .interactions = &.{"sit"} },
            .{ .position = .{ 0, 0, 0 }, .interactions = &.{"sit"} },
            .{ .position = .{ 1, 0, 0 }, .interactions = &.{"sit"} },
        },
    });

    var system = interactions.System.init(allocator);
    defer system.deinit();
    try system.register(1, .{ .id = "sit", .priority = 10, .max_distance = 0.5, .duration_ticks = 2 });

    var scheduler = actions.Scheduler.init(allocator);
    defer scheduler.deinit();

    var position = integrations.positionOr(null, 1, .{ 0, 0, 2 });
    const found = world.find(position, 4, null).?;
    const reservation = try world.reserve(sofa, found.slot, 1, 20, null);
    const action = try scheduler.submit(.{ .id = "sit", .owner = 1, .duration_ticks = 4 });
    try std.testing.expect(!integrations.requestMove(null, 1, found.position));

    position = found.position;
    var scene = Scene{ .position = position, .world = &world, .sofa = sofa };
    const query = interactions.Query{ .actor = 1, .distance = distanceTo, .context = &scene };
    const session = try system.begin(1, found.slot, "sit", query);
    system.tick(2);
    scheduler.tick(4);
    try std.testing.expectEqual(interactions.Status.completed, system.status(session).?);
    try std.testing.expectEqual(actions.Status.completed, scheduler.status(action).?);
    try std.testing.expect(world.release(reservation));

    const second = try world.reserve(sofa, found.slot, 2, 20, null);
    const cancelled = try scheduler.submit(.{ .id = "sit", .owner = 2, .duration_ticks = 4 });
    try std.testing.expect(scheduler.cancel(cancelled));
    try std.testing.expectEqual(@as(usize, 1), world.cancelOwner(2));
    try std.testing.expect(!world.reservations.isValid(second));
    try std.testing.expectEqual(smart_objects.SlotState.free, try world.slotState(sofa, found.slot));
}

test "effects change attributes used by the gameplay loop" {
    var set = attributes.AttributeSet.init(std.testing.allocator);
    defer set.deinit();
    try set.define("speed", 3);
    var board = effects.Board.init(std.testing.allocator);
    defer board.deinit();
    _ = try board.apply(&set, .{
        .id = "slow",
        .attribute = "speed",
        .operation = .{ .multiply = 0.5 },
        .duration_ticks = 1,
    });
    try std.testing.expectApproxEqAbs(@as(f32, 1.5), try set.value("speed"), 1e-5);
    board.tick(&set, 1);
    try std.testing.expectApproxEqAbs(@as(f32, 3), try set.value("speed"), 1e-5);
}
