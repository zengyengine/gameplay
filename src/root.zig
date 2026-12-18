//! zengy-gameplay public facade.
//!
//! Each module is also exposed as its own Zig module. Algorithm modules can run
//! without a Zengy `App`. Optional plugins live in `gameplay_plugin`.

/// Actions with lifecycle, progress, dependencies, and conflict policies.
pub const actions = @import("actions");
/// Interaction registration, discovery, execution, and cancellation.
pub const interactions = @import("interactions");
/// Smart objects with reservable use slots.
pub const smart_objects = @import("smart_objects");
/// Game-defined attributes backed by Foundation modifiers.
pub const attributes = @import("attributes");
/// Persistent and temporary effects that change attributes.
pub const effects = @import("effects");
/// Optional Character and Navigation hooks.
pub const integrations = @import("integrations");

test {
    _ = actions;
    _ = interactions;
    _ = smart_objects;
    _ = attributes;
    _ = effects;
    _ = integrations;
}
