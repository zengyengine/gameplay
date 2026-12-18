//! Attributes example: define a schema, apply a timed effect, and read the effective value.
const std = @import("std");
const gameplay_attributes = @import("gameplay_attributes");

pub fn main() !void {
    var gpa = std.heap.DebugAllocator(.{}){};
    defer _ = gpa.deinit();

    var store = gameplay_attributes.AttributeStore.init(gpa.allocator());
    defer store.deinit();

    const speed = try store.defineAttribute("character.speed", .{ .min = 0, .max = 20, .default = 5 });
    const subject: gameplay_attributes.Subject = 1;
    try store.setBase(subject, speed, 6, null);
    _ = try store.applyEffect(.{
        .subject = subject,
        .attribute = speed,
        .operation = .add,
        .value = 3,
        .duration_s = 1,
    }, null);

    const boosted = try store.effectiveValue(subject, speed);
    _ = try store.tick(1);
    const restored = try store.effectiveValue(subject, speed);
    if (boosted != 9 or restored != 6) return error.UnexpectedAttributes;
    std.debug.print("speed boosted={d:.1} restored={d:.1}\n", .{ boosted, restored });
}
