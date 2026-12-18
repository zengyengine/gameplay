//! Visual interaction example: hover a target, hold to use it, and show the rejection reason.
const std = @import("std");
const engine = @import("engine");
const canvas = @import("canvas");
const interaction = @import("gameplay_interaction");

const Target = struct {
    subject: u64,
    label: []const u8,
    x: f32,
    y: f32,
    radius: f32,
    priority: i32,
    hold_s: f32,
    used: bool = false,
};

const State = struct {
    canvas: *canvas.Canvas,
    controller: interaction.Controller = .{},
    targets: [3]Target = .{
        .{ .subject = 1, .label = "door", .x = 280, .y = 340, .radius = 54, .priority = 2, .hold_s = 0 },
        .{ .subject = 2, .label = "chest", .x = 550, .y = 340, .radius = 54, .priority = 1, .hold_s = 0.8 },
        .{ .subject = 3, .label = "npc", .x = 820, .y = 340, .radius = 54, .priority = 0, .hold_s = 0.4 },
    },
    holding_mouse: bool = false,
    status: [96]u8 = undefined,
    status_len: usize = 0,

    fn setStatus(self: *State, text: []const u8) void {
        const len = @min(text.len, self.status.len);
        @memcpy(self.status[0..len], text[0..len]);
        self.status_len = len;
    }

    fn targetAt(self: *State, subject: u64) ?*Target {
        for (&self.targets) |*target| {
            if (target.subject == subject) return target;
        }
        return null;
    }
};

fn distanceTo(context: ?*anyopaque, _: [3]f32, subject: u64) ?f32 {
    const state: *State = @ptrCast(@alignCast(context.?));
    const target = state.targetAt(subject) orelse return null;
    const dx = state.canvas.input.mouse_x - target.x;
    const dy = state.canvas.input.mouse_y - target.y;
    return @sqrt(dx * dx + dy * dy);
}

fn validate(context: ?*anyopaque, subject: u64, _: u64) ?interaction.FailureReason {
    const state: *State = @ptrCast(@alignCast(context.?));
    const target = state.targetAt(subject) orelse return .target_missing;
    return if (target.used) .condition_failed else null;
}

fn execute(context: ?*anyopaque, subject: u64, _: u64) ?interaction.FailureReason {
    const state: *State = @ptrCast(@alignCast(context.?));
    const target = state.targetAt(subject) orelse return .target_missing;
    target.used = true;
    return null;
}

fn hooks(state: *State) interaction.Hooks {
    return .{
        .context = state,
        .distance_to = distanceTo,
        .validate = validate,
        .execute = execute,
    };
}

fn collect(state: *State, buffer: *interaction.CandidateBuffer) void {
    buffer.clear();
    for (state.targets) |target| {
        const dx = state.canvas.input.mouse_x - target.x;
        const dy = state.canvas.input.mouse_y - target.y;
        buffer.push(.{
            .subject = target.subject,
            .prompt_id = target.subject,
            .range = target.radius + 18,
            .distance = @sqrt(dx * dx + dy * dy),
            .priority = target.priority,
            .enabled = true,
        }) catch return;
    }
}

fn update(ctx: *engine.SystemContext) !void {
    const state = ctx.resources.get(State) orelse return;
    var buffer = interaction.CandidateBuffer{};
    collect(state, &buffer);
    const chosen = interaction.candidates.best(buffer.slice(), 1);

    const mouse_down = state.canvas.input.mouse_down[0];
    if (mouse_down and !state.holding_mouse) {
        if (chosen) |candidate| {
            const target = state.targetAt(candidate.subject).?;
            const result = state.controller.begin(0, candidate, .{
                .prompt_id = candidate.prompt_id,
                .hold_s = target.hold_s,
            }, .{ 0, 0, 0 }, 1, hooks(state)) catch {
                state.setStatus("invalid interaction");
                state.holding_mouse = mouse_down;
                return;
            };
            switch (result) {
                .started => state.setStatus("holding"),
                .completed => state.setStatus("used"),
                .rejected => |reason| state.setStatus(@tagName(reason)),
            }
        } else {
            state.setStatus("nothing in range");
        }
    } else if (!mouse_down and state.holding_mouse and state.controller.isHolding(0)) {
        _ = state.controller.release(0) catch {};
        state.setStatus("released");
    }
    state.holding_mouse = mouse_down;

    var out: [interaction.controller.max_instigators]interaction.Outcome = undefined;
    const finished = state.controller.tick(@floatCast(ctx.deltaSeconds()), .{ 0, 0, 0 }, hooks(state), &out);
    if (finished > 0) {
        state.setStatus(if (out[0].result == .completed) "used" else @tagName(out[0].result.failed));
    }
}

fn render(ctx: *engine.SystemContext) !void {
    const state = ctx.resources.get(State) orelse return;
    const view = state.canvas;
    try view.begin(canvas.rgb(0.07, 0.09, 0.12));

    var buffer = interaction.CandidateBuffer{};
    collect(state, &buffer);
    const chosen = interaction.candidates.best(buffer.slice(), 1);

    for (state.targets) |target| {
        const selected = chosen != null and chosen.?.subject == target.subject;
        const color = if (target.used)
            canvas.rgba(0.35, 0.38, 0.42, 0.9)
        else if (selected)
            canvas.rgba(0.95, 0.72, 0.28, 0.95)
        else
            canvas.rgba(0.28, 0.55, 0.92, 0.9);
        try view.circle(target.x, target.y, target.radius, color);
        try view.text(target.x - 28, target.y - 8, target.label, canvas.rgb(0.96, 0.97, 0.98));
    }

    try view.circle(view.input.mouse_x, view.input.mouse_y, 6, canvas.rgb(0.95, 0.95, 0.98));
    try view.text(24, 24, "Interaction", canvas.rgb(0.95, 0.96, 0.98));
    try view.text(24, 52, "click the door, hold the chest or npc", canvas.rgb(0.78, 0.84, 0.92));
    if (state.status_len > 0) {
        try view.text(24, 80, state.status[0..state.status_len], canvas.rgb(0.95, 0.86, 0.55));
    }
    try view.present();
}

pub fn main() !void {
    var gpa: std.heap.DebugAllocator(.{}) = .init;
    defer _ = gpa.deinit();

    var app = engine.App.init(gpa.allocator(), .{});
    defer app.deinit();
    try canvas.Canvas.prepare(&app, "Zengy Gameplay - Interaction");
    try app.scheduler.addSystem(.{
        .name = "interaction_visual.update",
        .stage = .update,
        .run = update,
    });
    try app.scheduler.addSystem(.{
        .name = "interaction_visual.render",
        .stage = .render_extract,
        .run = render,
    });
    try app.initialize();

    var view = try canvas.Canvas.attach(&app);
    defer view.deinit();
    var state = State{ .canvas = &view };
    state.setStatus("ready");
    try app.resources.insert(State, state);
    try canvas.run(&app);
}
