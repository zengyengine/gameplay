//! Interaction example: rank candidates, start a hold, and execute only after validation.
const std = @import("std");
const gameplay_interaction = @import("gameplay_interaction");

const Scene = struct {
    used: bool = false,

    fn distanceTo(_: ?*anyopaque, _: [3]f32, subject: u64) ?f32 {
        return if (subject == 1) 1.0 else null;
    }

    fn validate(context: ?*anyopaque, _: u64, _: u64) ?gameplay_interaction.FailureReason {
        const self: *Scene = @ptrCast(@alignCast(context.?));
        return if (self.used) .condition_failed else null;
    }

    fn execute(context: ?*anyopaque, _: u64, _: u64) ?gameplay_interaction.FailureReason {
        const self: *Scene = @ptrCast(@alignCast(context.?));
        self.used = true;
        return null;
    }
};

pub fn main() !void {
    var scene = Scene{};
    const hooks = gameplay_interaction.Hooks{
        .context = &scene,
        .distance_to = Scene.distanceTo,
        .validate = Scene.validate,
        .execute = Scene.execute,
    };

    const candidates = [_]gameplay_interaction.Candidate{
        .{ .subject = 1, .prompt_id = 10, .range = 2, .distance = 1.4, .priority = 1 },
        .{ .subject = 2, .prompt_id = 11, .range = 2, .distance = 0.4, .priority = 0 },
    };
    const target = gameplay_interaction.candidates.best(&candidates, 1) orelse return error.NoCandidate;

    var controller = gameplay_interaction.Controller{};
    const started = try controller.begin(0, target, .{ .prompt_id = target.prompt_id, .hold_s = 0.5 }, .{ 0, 0, 0 }, 1, hooks);
    if (started != .started) return error.HoldDidNotStart;

    var out: [gameplay_interaction.controller.max_instigators]gameplay_interaction.Outcome = undefined;
    if (controller.tick(0.5, .{ 0, 0, 0 }, hooks, &out) != 1) return error.HoldDidNotFinish;
    if (out[0].result != .completed or !scene.used) return error.InteractionFailed;

    std.debug.print("interaction subject={d} completed={}\n", .{ out[0].subject, scene.used });
}
