//! Visual NPC example: actors walk to sofa slots, one cancels, and the slot frees.
const std = @import("std");
const engine = @import("engine");
const canvas = @import("canvas");
const interactions = @import("interactions");
const smart_objects = @import("smart_objects");

const Actor = struct {
    id: u64,
    x: f32,
    y: f32,
    slot: ?u32 = null,
    session: ?interactions.Handle = null,
    done: bool = false,
    cancelled: bool = false,
};

const State = struct {
    canvas: *canvas.Canvas,
    world: smart_objects.World,
    sofa: smart_objects.ObjectHandle,
    system: interactions.System,
    actors: [4]Actor,
    ticks: u32 = 0,
    status_buf: [96]u8 = undefined,
    status_len: usize = 0,

    fn setStatus(self: *State, text: []const u8) void {
        const len = @min(text.len, self.status_buf.len);
        @memcpy(self.status_buf[0..len], text[0..len]);
        self.status_len = len;
    }
};

fn worldToScreen(x: f32, z: f32) struct { x: f32, y: f32 } {
    return .{ .x = 550 + x * 70, .y = 380 - z * 70 };
}

fn distanceTo(context: ?*const anyopaque, target: u64) ?f32 {
    const state: *const State = @ptrCast(@alignCast(context.?));
    const slot = state.world.slotPosition(state.sofa, @intCast(target)) catch return null;
    // The active actor is encoded in the high bits by the caller through target only.
    // Distance uses the actor currently assigned to this slot.
    for (state.actors) |actor| {
        if (actor.slot != null and actor.slot.? == target) {
            const dx = actor.x - slot[0];
            const dz = actor.y - slot[2];
            return @sqrt(dx * dx + dz * dz);
        }
    }
    return null;
}

fn stepToward(actor: *Actor, destination: [3]f32) void {
    const dx = destination[0] - actor.x;
    const dz = destination[2] - actor.y;
    const distance = @sqrt(dx * dx + dz * dz);
    if (distance <= 0.08) {
        actor.x = destination[0];
        actor.y = destination[2];
        return;
    }
    actor.x += dx / distance * 0.08;
    actor.y += dz / distance * 0.08;
}

fn update(ctx: *engine.SystemContext) !void {
    const state = ctx.resources.get(State) orelse return;
    state.ticks += 1;

    if (state.ticks == 40 and !state.actors[1].cancelled) {
        _ = state.world.cancelOwner(state.actors[1].id);
        if (state.actors[1].session) |session| _ = state.system.cancel(session);
        state.actors[1].cancelled = true;
        state.actors[1].slot = null;
        state.setStatus("npc 2 cancelled and released the slot");
    }

    for (&state.actors) |*actor| {
        if (actor.done or actor.cancelled) continue;
        if (actor.slot == null) {
            const found = state.world.find(.{ actor.x, 0, actor.y }, 10, null) orelse continue;
            _ = state.world.reserve(state.sofa, found.slot, actor.id, 400, null) catch continue;
            actor.slot = found.slot;
        }
        const destination = state.world.slotPosition(state.sofa, actor.slot.?) catch continue;
        stepToward(actor, destination);
        const query = interactions.Query{
            .actor = actor.id,
            .distance = distanceTo,
            .context = state,
        };
        if (actor.session == null and state.system.availability(actor.slot.?, "sit", query) == .available) {
            actor.session = state.system.begin(actor.id, actor.slot.?, "sit", query) catch null;
        }
        if (actor.session) |session| {
            if (state.system.status(session) == .completed) {
                _ = state.world.cancelOwner(actor.id);
                actor.done = true;
                state.setStatus("an actor finished sitting");
            }
        }
    }

    state.system.tick(1);
    state.world.tick(1);
}

fn render(ctx: *engine.SystemContext) !void {
    const state = ctx.resources.get(State) orelse return;
    const view = state.canvas;
    try view.begin(canvas.rgb(0.08, 0.10, 0.14));

    var slot_index: u32 = 0;
    while (slot_index < 3) : (slot_index += 1) {
        const position = try state.world.slotPosition(state.sofa, slot_index);
        const screen = worldToScreen(position[0], position[2]);
        const slot_state = try state.world.slotState(state.sofa, slot_index);
        const color = switch (slot_state) {
            .free => canvas.rgba(0.28, 0.55, 0.92, 0.95),
            .partial => canvas.rgba(0.95, 0.72, 0.28, 0.95),
            .full => canvas.rgba(0.35, 0.72, 0.48, 0.95),
        };
        try view.circle(screen.x, screen.y, 22, color);
    }

    for (state.actors) |actor| {
        const screen = worldToScreen(actor.x, actor.y);
        const color = if (actor.cancelled)
            canvas.rgb(0.55, 0.32, 0.32)
        else if (actor.done)
            canvas.rgb(0.45, 0.78, 0.52)
        else
            canvas.rgb(0.92, 0.86, 0.55);
        try view.circle(screen.x, screen.y, 12, color);
    }

    try view.text(24, 24, "NPC smart objects", canvas.rgb(0.95, 0.96, 0.98));
    try view.text(24, 52, "actors reserve sofa slots, sit, or cancel", canvas.rgb(0.78, 0.84, 0.92));
    if (state.status_len > 0) {
        try view.text(24, 80, state.status_buf[0..state.status_len], canvas.rgb(0.95, 0.86, 0.55));
    }
    try view.present();
}

pub fn main() !void {
    var gpa: std.heap.DebugAllocator(.{}) = .init;
    defer _ = gpa.deinit();

    var app = engine.App.init(gpa.allocator(), .{});
    defer app.deinit();
    try canvas.Canvas.prepare(&app, "Zengy Gameplay - NPC");
    try app.scheduler.addSystem(.{
        .name = "npc_visual.update",
        .stage = .update,
        .run = update,
    });
    try app.scheduler.addSystem(.{
        .name = "npc_visual.render",
        .stage = .render_extract,
        .run = render,
    });
    try app.initialize();

    var view = try canvas.Canvas.attach(&app);
    defer view.deinit();

    var world = smart_objects.World.init(gpa.allocator());
    const sofa = try world.add(.{
        .id = "sofa",
        .slots = &.{
            .{ .position = .{ -1, 0, 0 }, .interactions = &.{"sit"} },
            .{ .position = .{ 0, 0, 0 }, .interactions = &.{"sit"} },
            .{ .position = .{ 1, 0, 0 }, .interactions = &.{"sit"} },
        },
    });
    var system = interactions.System.init(gpa.allocator());
    var slot_id: u32 = 0;
    while (slot_id < 3) : (slot_id += 1) {
        try system.register(slot_id, .{ .id = "sit", .priority = 10, .max_distance = 0.4, .duration_ticks = 20 });
    }

    var state = State{
        .canvas = &view,
        .world = world,
        .sofa = sofa,
        .system = system,
        .actors = .{
            .{ .id = 1, .x = -3, .y = 2 },
            .{ .id = 2, .x = 0, .y = 3 },
            .{ .id = 3, .x = 3, .y = 2 },
            .{ .id = 4, .x = 2, .y = -2 },
        },
    };
    state.setStatus("ready");
    try app.resources.insert(State, state);
    try canvas.run(&app);

    const stored = app.resources.get(State).?;
    stored.world.deinit();
    stored.system.deinit();
}
