//! Tags example: register owned names, query a set, and save by canonical name.
const std = @import("std");
const gameplay_tags = @import("gameplay_tags");

pub fn main() !void {
    var gpa = std.heap.DebugAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    var registry = gameplay_tags.TagRegistry.init(allocator);
    defer registry.deinit();

    const owner: u64 = 1;
    const stunned = try registry.register(owner, "character.state.stunned");
    _ = try registry.register(owner, "character.state.dead");

    var set = gameplay_tags.TagSet{};
    var added = gameplay_tags.TagSet{};
    added.set(stunned);
    const changed = try registry.applyChanges(&set, .{ .add = added });

    const query = try registry.query(.{
        .any = &.{"character.state"},
        .none = &.{"character.state.dead"},
        .hierarchical = true,
    });
    const matched = registry.matches(set, query);

    const saved = try gameplay_tags.serialization.encode(allocator, &registry, set, &.{});
    defer allocator.free(saved);

    if (!changed.changed() or !matched) return error.UnexpectedTags;
    std.debug.print("tags matched={} saved={s}\n", .{ matched, saved });
}
