//! Zengy plugin tests for gameplay tags.

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const gt = @import("gameplay_tags");
const plugin = @import("gameplay_plugin");

const tags = gt.tags;
const TagSet = tags.TagSet;

fn single(id: tags.TagId) TagSet {
    var set = TagSet{};
    set.set(id);
    return set;
}

test "module registers the component and resources and removes them on deinit" {
    var app = engine.App.init(testing.allocator, .{ .fixed_dt = 1.0 / 60.0 });
    defer app.deinit();

    try app.registerModule(plugin.tagsModule());
    try app.initialize();

    try testing.expect(app.resources.contains(tags.TagRegistry));
    try testing.expect(app.resources.contains(gt.ChangeQueue));
    const registry = app.resources.get(tags.TagRegistry).?;
    _ = try registry.register(1, "module.check");
    try testing.expectEqual(@as(usize, 2), registry.tagCount());
}

test "entity tags are component data and destruction leaves no registry reference" {
    var app = engine.App.init(testing.allocator, .{ .fixed_dt = 1.0 / 60.0 });
    defer app.deinit();
    try app.registerModule(plugin.tagsModule());
    try app.initialize();

    const registry = app.resources.get(tags.TagRegistry).?;
    const dead = try registry.register(1, "state.dead");

    const entity = try app.world.spawn();
    try app.world.set(entity, plugin.GameplayTags, .{ .set = single(dead) });
    const stored = app.world.getConst(entity, plugin.GameplayTags).?;
    try testing.expect(stored.set.has(dead));

    _ = try app.world.despawn(entity);
    try testing.expect(!app.world.isAlive(entity));
    try testing.expectEqual(@as(usize, 2), registry.tagCount());
    try testing.expectEqual(@as(u32, 1), registry.claimCount(dead));
}

var observed_changes: usize = 0;
var observed_subject: u64 = 0;

fn onTagsChanged(_: ?*anyopaque, event: engine.events.EventEnvelope) void {
    if (!std.mem.eql(u8, event.name, plugin.tags_changed_event_name)) return;
    const record = gt.changes.decodePayload(event.payload) orelse return;
    observed_changes += 1;
    observed_subject = record.subject;
}

test "flushChanges posts one event per real change, in order, and clears the queue" {
    var app = engine.App.init(testing.allocator, .{ .fixed_dt = 1.0 / 60.0 });
    defer app.deinit();
    try app.registerModule(plugin.tagsModule());
    try app.initialize();

    observed_changes = 0;
    observed_subject = 0;
    _ = try app.events.subscribe(9, plugin.tags_changed_event_name, onTagsChanged, null);

    const registry = app.resources.get(tags.TagRegistry).?;
    const id = try registry.register(1, "state.poisoned");
    const queue = app.resources.get(gt.ChangeQueue).?;

    try queue.push(.{ .subject = 42, .added = single(id), .removed = .{} });
    try queue.push(.{ .subject = 43, .added = .{}, .removed = .{} }); // dropped: no real change
    try testing.expectEqual(@as(usize, 1), queue.len());

    const posted = try plugin.flushChanges(&app);
    try testing.expectEqual(@as(usize, 1), posted);
    try testing.expectEqual(@as(usize, 0), queue.len());

    _ = app.events.drain();
    try testing.expectEqual(@as(usize, 1), observed_changes);
    try testing.expectEqual(@as(u64, 42), observed_subject);
}

test "TagsPlugin inserts the same resources as the module descriptor" {
    var app = engine.App.init(testing.allocator, .{ .fixed_dt = 1.0 / 60.0 });
    defer app.deinit();
    try app.addPlugin(plugin.TagsPlugin);
    try app.initialize();

    try testing.expect(app.resources.contains(tags.TagRegistry));
    try testing.expect(app.resources.contains(gt.ChangeQueue));
}
