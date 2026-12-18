//! zengy-gameplay public facade.
//!
//! Each module is also exposed as its own Zig module. Algorithms depend only on `std`
//! and can run without a Zengy `App`. Optional plugins live in `gameplay_plugin`.

/// Namespaced gameplay tags, owner claims, and hierarchical queries.
pub const gameplay_tags = @import("gameplay_tags");
/// Attributes, timed effects, stacking, and atomic batches.
pub const gameplay_attributes = @import("gameplay_attributes");
/// Interaction candidates, ranking, and hold sessions.
pub const gameplay_interaction = @import("gameplay_interaction");

test {
    _ = gameplay_tags;
    _ = gameplay_attributes;
    _ = gameplay_interaction;
}
