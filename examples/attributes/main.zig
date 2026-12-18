//! Attributes example: define game values and apply a Foundation modifier.
const std = @import("std");
const attributes = @import("attributes");

pub fn main() !void {
    var gpa = std.heap.DebugAllocator(.{}){};
    defer _ = gpa.deinit();

    var set = attributes.AttributeSet.init(gpa.allocator());
    defer set.deinit();
    try set.define("health", 100);
    try set.define("speed", 5);
    _ = try set.addModifier("speed", .{ .operation = .{ .multiply = 1.5 } });

    std.debug.print("health={d:.1} speed={d:.1}\n", .{
        try set.value("health"),
        try set.value("speed"),
    });
}
