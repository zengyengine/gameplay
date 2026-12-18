//! Optional Zengy plugins for Gameplay resources.
//!
//! Importing an algorithm module does not require this file or an `App`.

const std = @import("std");
const engine = @import("engine");
const actions = @import("actions");
const interactions = @import("interactions");
const smart_objects = @import("smart_objects");
const attributes = @import("attributes");
const effects = @import("effects");

/// Registers an action scheduler resource.
pub const ActionsPlugin = struct {
    pub const id = "zengy.gameplay.actions";

    pub fn build(app: *engine.App) !void {
        if (app.resources.get(actions.Scheduler) == null) {
            try app.resources.insert(actions.Scheduler, actions.Scheduler.init(app.allocator));
        }
    }
};

/// Registers an interaction system resource.
pub const InteractionsPlugin = struct {
    pub const id = "zengy.gameplay.interactions";

    pub fn build(app: *engine.App) !void {
        if (app.resources.get(interactions.System) == null) {
            try app.resources.insert(interactions.System, interactions.System.init(app.allocator));
        }
    }
};

/// Registers a smart-object world resource.
pub const SmartObjectsPlugin = struct {
    pub const id = "zengy.gameplay.smart_objects";

    pub fn build(app: *engine.App) !void {
        if (app.resources.get(smart_objects.World) == null) {
            try app.resources.insert(smart_objects.World, smart_objects.World.init(app.allocator));
        }
    }
};

/// Registers an attribute set resource.
pub const AttributesPlugin = struct {
    pub const id = "zengy.gameplay.attributes";

    pub fn build(app: *engine.App) !void {
        if (app.resources.get(attributes.AttributeSet) == null) {
            try app.resources.insert(attributes.AttributeSet, attributes.AttributeSet.init(app.allocator));
        }
    }
};

/// Registers an effect board resource.
pub const EffectsPlugin = struct {
    pub const id = "zengy.gameplay.effects";

    pub fn build(app: *engine.App) !void {
        if (app.resources.get(effects.Board) == null) {
            try app.resources.insert(effects.Board, effects.Board.init(app.allocator));
        }
    }
};

test "gameplay plugins insert resources into a headless app" {
    var app = engine.App.init(std.testing.allocator, .{});
    defer app.deinit();
    try app.addPlugin(ActionsPlugin);
    try app.addPlugin(InteractionsPlugin);
    try app.addPlugin(SmartObjectsPlugin);
    try app.addPlugin(AttributesPlugin);
    try app.addPlugin(EffectsPlugin);
    try app.initialize();
    try std.testing.expect(app.resources.get(actions.Scheduler) != null);
    try std.testing.expect(app.resources.get(interactions.System) != null);
    try std.testing.expect(app.resources.get(smart_objects.World) != null);
    try std.testing.expect(app.resources.get(attributes.AttributeSet) != null);
    try std.testing.expect(app.resources.get(effects.Board) != null);
}
