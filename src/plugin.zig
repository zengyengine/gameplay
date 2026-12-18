//! Optional Zengy plugins for gameplay tags, attributes, and interaction.
//!
//! Importing the algorithm modules does not require this file or an `App`.
//! Plugins are registered explicitly. `module()` remains available for callers that
//! still compose with `App.registerModule`.

const std = @import("std");
const engine = @import("engine");
const gameplay_tags = @import("gameplay_tags");
const gameplay_attributes = @import("gameplay_attributes");
const gameplay_interaction = @import("gameplay_interaction");

/// Converts SDK picking hits into interaction candidates.
pub const picking_adapter = @import("picking_adapter.zig");

const tags = gameplay_tags.tags;
const changes = gameplay_tags.changes;
const AttributeStore = gameplay_attributes.AttributeStore;
const EffectDesc = gameplay_attributes.EffectDesc;
const EffectHandle = gameplay_attributes.EffectHandle;
const Event = gameplay_attributes.Event;

/// Entity component holding the bounded tag set.
pub const GameplayTags = struct {
    set: tags.TagSet = .{},
};

/// App-owned interaction sessions for every input slot.
pub const InteractionController = gameplay_interaction.Controller;

/// Event name posted by `flushChanges`.
pub const tags_changed_event_name = "gameplay.tags.changed";
/// Event name posted by `flushEvents`.
pub const attributes_changed_event_name = "gameplay.attributes.changed";

/// Errors specific to plugin lifecycle and event delivery.
pub const PluginError = error{
    AlreadyRegistered,
    NotRegistered,
};

/// Largest encoded attribute event payload in bytes.
pub const max_payload_len: usize = 28;

/// Fixed-size payload for one attribute event. Use `bytes[0..len]` as the event payload.
pub const EncodedEvent = struct {
    bytes: [max_payload_len]u8 = @splat(0),
    len: usize = 0,
};

/// Registers the tag registry, change queue, and `GameplayTags` component.
pub const TagsPlugin = struct {
    pub const id = "zengy.gameplay.tags";
    pub const version = "0.1.0";

    pub fn build(app: *engine.App) !void {
        try buildTags(app);
    }

    pub fn rollback(app: *engine.App) void {
        stopTags(app);
    }

    pub fn stop(app: *engine.App) void {
        stopTags(app);
    }
};

/// Registers `AttributeStore` and releases a subject's state when its entity despawns.
pub const AttributesPlugin = struct {
    pub const id = "zengy.gameplay.attributes";
    pub const version = "0.1.0";

    pub fn build(app: *engine.App) !void {
        try buildAttributes(app);
    }

    pub fn rollback(app: *engine.App) void {
        stopAttributes(app);
    }

    pub fn stop(app: *engine.App) void {
        stopAttributes(app);
    }
};

/// Inserts one `InteractionController` resource. The game calls `tick` itself.
pub const InteractionPlugin = struct {
    pub const id = "zengy.gameplay.interaction";
    pub const version = "0.1.0";

    pub fn build(app: *engine.App) !void {
        try buildInteraction(app);
    }

    pub fn rollback(app: *engine.App) void {
        stopInteraction(app);
    }

    pub fn stop(app: *engine.App) void {
        stopInteraction(app);
    }
};

/// Posts every queued tag change as a `gameplay.tags.changed` event, then clears the queue.
///
/// Call this at one documented boundary per frame, after the systems that edit tags have run.
/// Events posted before an error are kept by the event bus, and the queue is not cleared.
/// Returns the number of events posted.
pub fn flushChanges(app: *engine.App) !usize {
    const queue = app.resources.get(changes.ChangeQueue) orelse return PluginError.NotRegistered;
    var posted: usize = 0;
    for (queue.records.items) |record| {
        const payload = changes.encodePayload(record);
        try app.events.post(.{
            .name = tags_changed_event_name,
            .payload = &payload,
            .entity_handle = record.subject,
        });
        posted += 1;
    }
    queue.clear();
    return posted;
}

/// Encodes an attribute event with a kind byte followed by little-endian fields.
pub fn encodeEvent(event: Event) EncodedEvent {
    var out = EncodedEvent{};
    switch (event) {
        .attribute_changed => |change| {
            out.bytes[0] = 1;
            writeU64(&out.bytes, 1, change.subject);
            writeU16(&out.bytes, 9, change.attribute);
            out.bytes[11] = if (change.old != null) 1 else 0;
            writeU64(&out.bytes, 12, @bitCast(change.old orelse 0));
            writeU64(&out.bytes, 20, @bitCast(change.new));
            out.len = 28;
        },
        .effect_added => |added| {
            out.bytes[0] = 2;
            writeU64(&out.bytes, 1, added.handle.sequence);
            writeU64(&out.bytes, 9, added.subject);
            writeU16(&out.bytes, 17, added.attribute);
            out.len = 19;
        },
        .effect_removed => |removed| {
            out.bytes[0] = 3;
            writeU64(&out.bytes, 1, removed.handle.sequence);
            writeU64(&out.bytes, 9, removed.subject);
            writeU16(&out.bytes, 17, removed.attribute);
            out.bytes[19] = @intFromEnum(removed.reason);
            out.len = 20;
        },
    }
    return out;
}

/// Decodes a payload produced by `encodeEvent`. Returns null for malformed input.
pub fn decodeEvent(bytes: []const u8) ?Event {
    if (bytes.len == 0) return null;
    switch (bytes[0]) {
        1 => {
            if (bytes.len != 28) return null;
            return .{ .attribute_changed = .{
                .subject = readU64(bytes, 1),
                .attribute = readU16(bytes, 9),
                .old = if (bytes[11] == 1) @as(f64, @bitCast(readU64(bytes, 12))) else null,
                .new = @bitCast(readU64(bytes, 20)),
            } };
        },
        2 => {
            if (bytes.len != 19) return null;
            return .{ .effect_added = .{
                .handle = .{ .sequence = readU64(bytes, 1) },
                .subject = readU64(bytes, 9),
                .attribute = readU16(bytes, 17),
            } };
        },
        3 => {
            if (bytes.len != 20) return null;
            const reason: gameplay_attributes.store.RemoveReason = switch (bytes[19]) {
                0 => .cancelled,
                1 => .expired,
                else => return null,
            };
            return .{ .effect_removed = .{
                .handle = .{ .sequence = readU64(bytes, 1) },
                .subject = readU64(bytes, 9),
                .attribute = readU16(bytes, 17),
                .reason = reason,
            } };
        },
        else => return null,
    }
}

/// Posts every pending store event as `gameplay.attributes.changed`, in production order,
/// then clears the store's queue. If posting fails partway, already posted events stay
/// posted and the queue is kept. Returns the number of events posted.
pub fn flushEvents(app: *engine.App) !usize {
    const store = app.resources.get(AttributeStore) orelse return PluginError.NotRegistered;
    const pending = store.pendingEvents();
    for (pending) |event| {
        const encoded = encodeEvent(event);
        try app.events.post(.{
            .name = attributes_changed_event_name,
            .payload = encoded.bytes[0..encoded.len],
            .entity_handle = subjectOf(event),
        });
    }
    const posted = pending.len;
    store.clearEvents();
    return posted;
}

/// Applies a modifier to a live entity. A dead entity fails with `InvalidSubject`.
pub fn applyEffectTo(app: *engine.App, target: engine.EntityHandle, desc: EffectDesc) !EffectHandle {
    if (!app.world.isAlive(target)) return gameplay_attributes.AttributeError.InvalidSubject;
    const store = app.resources.get(AttributeStore) orelse return PluginError.NotRegistered;
    var checked = desc;
    checked.subject = target.toU64();
    return store.applyEffect(checked, null);
}

/// Sets a base value on a live entity. A dead entity fails with `InvalidSubject`.
pub fn setBaseOf(app: *engine.App, target: engine.EntityHandle, attribute: gameplay_attributes.AttributeId, value: f64) !void {
    if (!app.world.isAlive(target)) return gameplay_attributes.AttributeError.InvalidSubject;
    const store = app.resources.get(AttributeStore) orelse return PluginError.NotRegistered;
    try store.setBase(target.toU64(), attribute, value, null);
}

/// `engine.Module` descriptor for gameplay tags. Prefer `TagsPlugin` with `App.addPlugin`.
pub fn tagsModule() engine.Module {
    return .{
        .descriptor = .{
            .id = "gameplay.tags",
            .version = "0.1.0",
            .provides_capabilities = &.{"gameplay.tags/1"},
        },
        .build = buildTagsRaw,
        .rollback = stopTagsRaw,
        .stop = stopTagsRaw,
    };
}

/// `engine.Module` descriptor for gameplay attributes. Prefer `AttributesPlugin`.
pub fn attributesModule() engine.Module {
    return .{
        .descriptor = .{
            .id = "gameplay.attributes",
            .version = "0.1.0",
            .provides_capabilities = &.{"gameplay.attributes/1"},
        },
        .build = buildAttributesRaw,
        .rollback = stopAttributesRaw,
        .stop = stopAttributesRaw,
    };
}

/// `engine.Module` descriptor for gameplay interaction. Prefer `InteractionPlugin`.
pub fn interactionModule() engine.Module {
    return .{
        .descriptor = .{
            .id = "gameplay.interaction",
            .version = "0.1.0",
            .provides_capabilities = &.{"gameplay.interaction/1"},
        },
        .build = buildInteractionRaw,
        .rollback = stopInteractionRaw,
        .stop = stopInteractionRaw,
    };
}

fn buildTags(app: *engine.App) !void {
    if (app.resources.contains(tags.TagRegistry) or app.resources.contains(changes.ChangeQueue)) {
        return PluginError.AlreadyRegistered;
    }
    _ = try app.registerComponent(GameplayTags);

    var registry = tags.TagRegistry.init(app.allocator);
    app.resources.insert(tags.TagRegistry, registry) catch |err| {
        registry.deinit();
        return err;
    };
    errdefer _ = app.resources.remove(tags.TagRegistry);

    var queue = changes.ChangeQueue.init(app.allocator);
    app.resources.insert(changes.ChangeQueue, queue) catch |err| {
        queue.deinit();
        return err;
    };
}

fn stopTags(app: *engine.App) void {
    _ = app.resources.remove(changes.ChangeQueue);
    _ = app.resources.remove(tags.TagRegistry);
}

fn buildAttributes(app: *engine.App) !void {
    if (app.resources.contains(AttributeStore)) return PluginError.AlreadyRegistered;

    var store = AttributeStore.init(app.allocator);
    app.resources.insert(AttributeStore, store) catch |err| {
        store.deinit();
        return err;
    };
    errdefer _ = app.resources.remove(AttributeStore);

    const stored = app.resources.get(AttributeStore).?;
    stored.observer_id = try app.world.addDespawnObserver(onDespawn, stored);
}

fn stopAttributes(app: *engine.App) void {
    const stored = app.resources.get(AttributeStore) orelse return;
    // Remove the observer before the resource, so it can never run against freed storage.
    if (stored.observer_id) |id| {
        _ = app.world.removeDespawnObserver(id);
        stored.observer_id = null;
    }
    _ = app.resources.remove(AttributeStore);
}

fn buildInteraction(app: *engine.App) !void {
    if (app.resources.contains(InteractionController)) return PluginError.AlreadyRegistered;
    try app.resources.insert(InteractionController, .{});
}

fn stopInteraction(app: *engine.App) void {
    _ = app.resources.remove(InteractionController);
}

fn buildTagsRaw(raw_app: *anyopaque) !void {
    try buildTags(@ptrCast(@alignCast(raw_app)));
}

fn stopTagsRaw(raw_app: *anyopaque) void {
    stopTags(@ptrCast(@alignCast(raw_app)));
}

fn buildAttributesRaw(raw_app: *anyopaque) !void {
    try buildAttributes(@ptrCast(@alignCast(raw_app)));
}

fn stopAttributesRaw(raw_app: *anyopaque) void {
    stopAttributes(@ptrCast(@alignCast(raw_app)));
}

fn buildInteractionRaw(raw_app: *anyopaque) !void {
    try buildInteraction(@ptrCast(@alignCast(raw_app)));
}

fn stopInteractionRaw(raw_app: *anyopaque) void {
    stopInteraction(@ptrCast(@alignCast(raw_app)));
}

fn subjectOf(event: Event) u64 {
    return switch (event) {
        .attribute_changed => |change| change.subject,
        .effect_added => |added| added.subject,
        .effect_removed => |removed| removed.subject,
    };
}

fn onDespawn(user_data: ?*anyopaque, entity: engine.EntityHandle) void {
    const store: *AttributeStore = @ptrCast(@alignCast(user_data.?));
    store.releaseSubject(entity.toU64());
}

fn writeU64(bytes: *[max_payload_len]u8, offset: usize, value: u64) void {
    std.mem.writeInt(u64, bytes[offset..][0..8], value, .little);
}

fn writeU16(bytes: *[max_payload_len]u8, offset: usize, value: u16) void {
    std.mem.writeInt(u16, bytes[offset..][0..2], value, .little);
}

fn readU64(bytes: []const u8, offset: usize) u64 {
    return std.mem.readInt(u64, bytes[offset..][0..8], .little);
}

fn readU16(bytes: []const u8, offset: usize) u16 {
    return std.mem.readInt(u16, bytes[offset..][0..2], .little);
}

test {
    _ = picking_adapter;
}
