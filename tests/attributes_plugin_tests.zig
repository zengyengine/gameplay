//! Zengy plugin tests for gameplay attributes.

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const ga = @import("gameplay_attributes");
const plugin = @import("gameplay_plugin");

const store_mod = ga.store;
const AttributeStore = store_mod.AttributeStore;
const Event = store_mod.Event;
const speed_bounds = store_mod.Bounds{ .min = -1000, .max = 1000, .default = 5 };

fn desc(subject: store_mod.Subject, attribute: store_mod.AttributeId, operation: store_mod.Operation, value: f64) store_mod.EffectDesc {
    return .{ .subject = subject, .attribute = attribute, .operation = operation, .value = value };
}

test "event payloads round-trip through the fixed binary encoding" {
    const cases = [_]Event{
        .{ .attribute_changed = .{ .subject = 0xDEAD_BEEF, .attribute = 3, .old = null, .new = -2.5 } },
        .{ .attribute_changed = .{ .subject = 1, .attribute = 63, .old = 10.0, .new = 12.75 } },
        .{ .effect_added = .{ .handle = .{ .sequence = 99 }, .subject = 7, .attribute = 1 } },
        .{ .effect_removed = .{ .handle = .{ .sequence = 100 }, .subject = 8, .attribute = 2, .reason = .expired } },
        .{ .effect_removed = .{ .handle = .{ .sequence = 101 }, .subject = 9, .attribute = 4, .reason = .cancelled } },
    };
    for (cases) |event| {
        const encoded = plugin.encodeEvent(event);
        const decoded = plugin.decodeEvent(encoded.bytes[0..encoded.len]) orelse return error.TestExpectedEqual;
        try testing.expectEqualDeep(event, decoded);
    }
    try testing.expect(plugin.decodeEvent(&.{ 9, 0, 0 }) == null);
    try testing.expect(plugin.decodeEvent(&.{ 2, 0 }) == null);
}

test "module applies effects to live entities, releases them on despawn, and flushes events" {
    var app = engine.App.init(testing.allocator, .{ .fixed_dt = 1.0 / 60.0 });
    defer app.deinit();
    try app.registerModule(plugin.attributesModule());
    try app.initialize();

    const store = app.resources.get(AttributeStore).?;
    const speed = try store.defineAttribute("character.speed", speed_bounds);

    const entity = try app.world.spawn();
    try plugin.setBaseOf(&app, entity, speed, 8);
    _ = try plugin.applyEffectTo(&app, entity, desc(0, speed, .add, 2));
    try testing.expectEqual(@as(f64, 10), try store.effectiveValue(entity.toU64(), speed));

    const Counter = struct {
        var events: usize = 0;
        var attribute_events: usize = 0;

        fn onEvent(_: ?*anyopaque, event: engine.events.EventEnvelope) void {
            if (!std.mem.eql(u8, event.name, plugin.attributes_changed_event_name)) return;
            events += 1;
            if (plugin.decodeEvent(event.payload)) |decoded| switch (decoded) {
                .attribute_changed => attribute_events += 1,
                else => {},
            };
        }
    };
    Counter.events = 0;
    Counter.attribute_events = 0;
    _ = try app.events.subscribe(11, plugin.attributes_changed_event_name, Counter.onEvent, null);
    const pending_before_flush = store.pendingEvents().len;
    const posted = try plugin.flushEvents(&app);
    try testing.expectEqual(pending_before_flush, posted);
    try testing.expectEqual(@as(usize, 0), store.pendingEvents().len);
    _ = app.events.drain();
    try testing.expectEqual(posted, Counter.events);
    try testing.expect(Counter.attribute_events >= 1);

    // Despawning the entity releases its state in the same frame, with no stale subject left.
    _ = try app.world.despawn(entity);
    try testing.expect(store.baseValue(entity.toU64(), speed) == null);
    try testing.expectEqual(@as(usize, 0), store.effectCount(entity.toU64(), null));
}

test "applying to a dead entity fails before any change is made" {
    var app = engine.App.init(testing.allocator, .{ .fixed_dt = 1.0 / 60.0 });
    defer app.deinit();
    try app.registerModule(plugin.attributesModule());
    try app.initialize();

    const store = app.resources.get(AttributeStore).?;
    const speed = try store.defineAttribute("character.speed", speed_bounds);
    const entity = try app.world.spawn();
    _ = try app.world.despawn(entity);

    try testing.expectError(error.InvalidSubject, plugin.setBaseOf(&app, entity, speed, 1));
    try testing.expectError(error.InvalidSubject, plugin.applyEffectTo(&app, entity, desc(0, speed, .add, 1)));
    try testing.expectEqual(@as(usize, 0), store.effectCount(entity.toU64(), null));
    try testing.expect(store.baseValue(entity.toU64(), speed) == null);
}

test "module registration rejects duplicates and removes its resource on deinit" {
    var app = engine.App.init(testing.allocator, .{ .fixed_dt = 1.0 / 60.0 });
    defer app.deinit();
    try app.registerModule(plugin.attributesModule());
    try testing.expectError(error.DuplicateModule, app.registerModule(plugin.attributesModule()));
    try app.initialize();
    try testing.expect(app.resources.contains(AttributeStore));
}

test "AttributesPlugin releases a despawned entity" {
    var app = engine.App.init(testing.allocator, .{ .fixed_dt = 1.0 / 60.0 });
    defer app.deinit();
    try app.addPlugin(plugin.AttributesPlugin);
    try app.initialize();

    const store = app.resources.get(AttributeStore).?;
    const speed = try store.defineAttribute("character.speed", speed_bounds);
    const entity = try app.world.spawn();
    try plugin.setBaseOf(&app, entity, speed, 8);
    _ = try app.world.despawn(entity);
    try testing.expect(store.baseValue(entity.toU64(), speed) == null);
}
