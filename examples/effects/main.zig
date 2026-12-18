//! Effects example: apply a temporary speed change, then let it expire.
const std = @import("std");
const attributes = @import("attributes");
const effects = @import("effects");

pub fn main() !void {
    var gpa = std.heap.DebugAllocator(.{}){};
    defer _ = gpa.deinit();

    var set = attributes.AttributeSet.init(gpa.allocator());
    defer set.deinit();
    try set.define("speed", 4);

    var board = effects.Board.init(gpa.allocator());
    defer board.deinit();
    _ = try board.apply(&set, .{
        .id = "haste",
        .attribute = "speed",
        .operation = .{ .add = 2 },
        .duration_ticks = 2,
    });
    const boosted = try set.value("speed");
    board.tick(&set, 2);
    const restored = try set.value("speed");

    std.debug.print("boosted={d:.1} restored={d:.1}\n", .{ boosted, restored });
}
