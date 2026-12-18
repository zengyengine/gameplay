//! Actions example: run a sequence, then cancel a conflicting follow-up.
const std = @import("std");
const actions = @import("actions");

pub fn main() !void {
    var gpa = std.heap.DebugAllocator(.{}){};
    defer _ = gpa.deinit();

    var scheduler = actions.Scheduler.init(gpa.allocator());
    defer scheduler.deinit();

    const routine = try scheduler.submitSequence(1, "open-door", &.{
        .{ .id = "approach", .owner = 1, .duration_ticks = 2 },
        .{ .id = "open", .owner = 1, .duration_ticks = 1 },
    });
    scheduler.tick(2);
    scheduler.tick(1);

    const busy = try scheduler.submit(.{
        .id = "wait",
        .owner = 1,
        .duration_ticks = 4,
        .conflict_group = 1,
    });
    const rejected = try scheduler.submit(.{
        .id = "other",
        .owner = 1,
        .duration_ticks = 1,
        .conflict_group = 1,
        .conflict_policy = .reject,
    });
    _ = scheduler.cancel(busy);

    if (scheduler.status(routine) != .completed or scheduler.status(rejected) != .failed) {
        return error.UnexpectedActions;
    }
    std.debug.print("sequence={s} rejected={s}\n", .{
        @tagName(scheduler.status(routine).?),
        @tagName(scheduler.status(rejected).?),
    });
}
