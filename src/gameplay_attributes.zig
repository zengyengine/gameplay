//! Numeric attributes, timed effects, atomic command batches, and stable save keys.
//!
//! This module depends only on `std`. The game defines its own attributes. Foundation
//! modifiers are a different primitive and do not replace stacking, veto, or save keys.

/// Attribute schema, base values, modifiers, evaluation, and command batches.
pub const store = @import("store.zig");
/// Save format for base values and persistent effects.
pub const serialization = @import("attribute_serialization.zig");

pub const AttributeId = store.AttributeId;
pub const AttributeStore = store.AttributeStore;
pub const AttributeError = store.AttributeError;
pub const Bounds = store.Bounds;
pub const Subject = store.Subject;
pub const Operation = store.Operation;
pub const StackPolicy = store.StackPolicy;
pub const EffectDesc = store.EffectDesc;
pub const EffectHandle = store.EffectHandle;
pub const Command = store.Command;
pub const Veto = store.Veto;
pub const Event = store.Event;
pub const KeyMap = serialization.KeyMap;

test {
    _ = store;
    _ = serialization;
}
