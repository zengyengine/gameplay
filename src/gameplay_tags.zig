//! Namespaced gameplay tags: owners, hierarchical queries, and name-based saves.
//!
//! This module depends only on `std`. Entity handles stay in the optional Zengy plugin.
//! Foundation `@import("tags")` is a different, lower-level primitive and is not replaced here.

/// Registry, tag sets, queries, and name normalization.
pub const tags = @import("tags.zig");
/// Buffered change records and event payload encoding.
pub const changes = @import("changes.zig");
/// Save-data encoding through stable names.
pub const serialization = @import("tag_serialization.zig");

pub const TagId = tags.TagId;
pub const TagSet = tags.TagSet;
pub const TagRegistry = tags.TagRegistry;
pub const TagError = tags.TagError;
pub const Query = tags.Query;
pub const QuerySpec = tags.QuerySpec;
pub const TagChanges = tags.TagChanges;
pub const ChangeResult = tags.ChangeResult;
pub const ChangeRecord = changes.ChangeRecord;
pub const ChangeQueue = changes.ChangeQueue;
pub const UnknownPolicy = serialization.UnknownPolicy;

test {
    _ = tags;
    _ = changes;
    _ = serialization;
}
