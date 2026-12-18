//! Zengy plugin tests for gameplay interaction and the picking adapter.

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const picking = @import("picking");
const gi = @import("gameplay_interaction");
const plugin = @import("gameplay_plugin");

const candidates = gi.candidates;
const origin = [3]f32{ 0, 0, 0 };
const all_layers: u64 = std.math.maxInt(u64);

test "picking adapter reads SDK interactables, skips dead and UI hits, and respects visibility" {
    var app = engine.App.init(testing.allocator, .{ .fixed_dt = 1.0 / 60.0 });
    defer app.deinit();

    const door = try app.world.spawn();
    try app.world.set(door, picking.Interactable, .{ .prompt_id = 7, .range = 3, .priority = 2, .require_line_of_sight = true });
    const coin = try app.world.spawn();
    try app.world.set(coin, picking.Interactable, .{ .prompt_id = 8, .range = 2, .priority = 0 });
    const gone = try app.world.spawn();
    try app.world.set(gone, picking.Interactable, .{ .prompt_id = 9, .range = 2, .priority = 5 });
    _ = try app.world.despawn(gone);
    const plain = try app.world.spawn();

    const hits = [_]picking.PickHit{
        .{ .entity = door, .backend_kind = .world_3d, .hit_world = .{ 2, 0, 0 } },
        .{ .entity = coin, .backend_kind = .world_3d, .hit_world = .{ 1, 0, 0 } },
        .{ .entity = gone, .backend_kind = .world_3d, .hit_world = .{ 0.5, 0, 0 } },
        .{ .entity = plain, .backend_kind = .world_3d, .hit_world = .{ 0.25, 0, 0 } },
        .{ .entity = coin, .backend_kind = .ui, .hit_world = .{ 0.1, 0, 0 } },
    };

    var buffer = candidates.CandidateBuffer{};
    try plugin.picking_adapter.fromHits(&app.world, &hits, origin, null, &buffer);
    try testing.expectEqual(@as(usize, 2), buffer.slice().len);

    // Without a visibility provider, the door fails closed and the coin wins.
    const without_los = candidates.best(buffer.slice(), all_layers).?;
    try testing.expectEqual(coin.toU64(), without_los.subject);
    try testing.expectEqual(@as(u64, 8), without_los.prompt_id);

    // With a provider that reports the door visible, its higher priority wins.
    const Los = struct {
        fn check(context: ?*anyopaque, query_origin: [3]f32, subject: u64) ?candidates.Visibility {
            _ = context;
            _ = query_origin;
            _ = subject;
            return .visible;
        }
    };
    try plugin.picking_adapter.fromHits(&app.world, &hits, origin, .{ .check = Los.check }, &buffer);
    const with_los = candidates.best(buffer.slice(), all_layers).?;
    try testing.expectEqual(door.toU64(), with_los.subject);
    try testing.expectEqual(@as(u64, 7), with_los.prompt_id);
}

test "picking adapter fails explicitly when hits exceed the fixed candidate buffer" {
    var app = engine.App.init(testing.allocator, .{ .fixed_dt = 1.0 / 60.0 });
    defer app.deinit();

    var hits: [candidates.max_candidates + 1]picking.PickHit = undefined;
    for (&hits, 0..) |*hit, index| {
        const entity = try app.world.spawn();
        try app.world.set(entity, picking.Interactable, .{ .prompt_id = @intCast(index), .range = 5 });
        hit.* = .{ .entity = entity, .backend_kind = .world_3d, .hit_world = .{ @floatFromInt(index), 0, 0 } };
    }

    var buffer = candidates.CandidateBuffer{};
    try testing.expectError(error.CapacityExceeded, plugin.picking_adapter.fromHits(&app.world, &hits, origin, null, &buffer));
    // The overflow is reported, not dropped silently: the candidates that fit stay in the buffer in hit order.
    try testing.expectEqual(candidates.max_candidates, buffer.slice().len);
}

test "module installs one controller resource and removes it on deinit" {
    var app = engine.App.init(testing.allocator, .{ .fixed_dt = 1.0 / 60.0 });
    defer app.deinit();
    try app.registerModule(plugin.interactionModule());
    try app.initialize();

    try testing.expect(app.resources.contains(plugin.InteractionController));
    const sessions = app.resources.get(plugin.InteractionController).?;
    try testing.expect(!sessions.isHolding(0));
}

test "InteractionPlugin inserts one controller resource" {
    var app = engine.App.init(testing.allocator, .{ .fixed_dt = 1.0 / 60.0 });
    defer app.deinit();
    try app.addPlugin(plugin.InteractionPlugin);
    try app.initialize();

    const sessions = app.resources.get(plugin.InteractionController).?;
    try testing.expect(!sessions.isHolding(0));
}
