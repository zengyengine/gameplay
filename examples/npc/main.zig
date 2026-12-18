//! NPC example: locate a sofa, reserve slots, interact, and cancel one action.
//!
//! Character and Navigation packages are absent. The demo supplies positions and
//! steps each actor toward the reserved slot.
const std = @import("std");
const actions = @import("actions");
const interactions = @import("interactions");
const smart_objects = @import("smart_objects");
const integrations = @import("integrations");

const Actor = struct {
    id: u64,
    position: [3]f32,
    slot: ?u32 = null,
    session: ?interactions.Handle = null,
    action: ?actions.Handle = null,
    done: bool = false,
    cancelled: bool = false,
};

const Scene = struct {
    position: [3]f32,
    world: *smart_objects.World,
    sofa: smart_objects.ObjectHandle,
};

fn distanceTo(context: ?*const anyopaque, target: u64) ?f32 {
    const scene: *const Scene = @ptrCast(@alignCast(context.?));
    const slot = scene.world.slotPosition(scene.sofa, @intCast(target)) catch return null;
    const dx = scene.position[0] - slot[0];
    const dz = scene.position[2] - slot[2];
    return @sqrt(dx * dx + dz * dz);
}

fn stepToward(position: *[3]f32, destination: [3]f32) void {
    const dx = destination[0] - position[0];
    const dz = destination[2] - position[2];
    const distance = @sqrt(dx * dx + dz * dz);
    if (distance <= 0.4) {
        position.* = destination;
        return;
    }
    position[0] += dx / distance * 0.4;
    position[2] += dz / distance * 0.4;
}

pub fn main() !void {
    var gpa = std.heap.DebugAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    var world = smart_objects.World.init(allocator);
    defer world.deinit();
    const sofa = try world.add(.{
        .id = "sofa",
        .slots = &.{
            .{ .position = .{ -1, 0, 0 }, .interactions = &.{"sit"} },
            .{ .position = .{ 0, 0, 0 }, .interactions = &.{"sit"} },
            .{ .position = .{ 1, 0, 0 }, .interactions = &.{"sit"} },
        },
    });

    var interaction_system = interactions.System.init(allocator);
    defer interaction_system.deinit();
    var slot_id: u32 = 0;
    while (slot_id < 3) : (slot_id += 1) {
        try interaction_system.register(slot_id, .{
            .id = "sit",
            .priority = 10,
            .max_distance = 0.6,
            .duration_ticks = 2,
        });
    }

    var scheduler = actions.Scheduler.init(allocator);
    defer scheduler.deinit();

    var actors = [_]Actor{
        .{ .id = 1, .position = .{ -3, 0, 2 } },
        .{ .id = 2, .position = .{ 0, 0, 3 } },
        .{ .id = 3, .position = .{ 3, 0, 2 } },
        .{ .id = 4, .position = .{ 2, 0, -2 } },
    };
    const Reservation = @TypeOf(try world.reserve(sofa, 0, 99, 8, null));
    var held: [4]?Reservation = .{ null, null, null, null };

    var seated: u32 = 0;
    var cancelled: u32 = 0;
    var tick: u32 = 0;
    while (tick < 30) : (tick += 1) {
        if (tick == 3 and !actors[1].cancelled) {
            if (held[1]) |reservation| _ = world.release(reservation);
            if (actors[1].session) |session| _ = interaction_system.cancel(session);
            if (actors[1].action) |action| _ = scheduler.cancel(action);
            actors[1].cancelled = true;
            actors[1].slot = null;
            held[1] = null;
            cancelled += 1;
        }

        for (&actors, 0..) |*actor, i| {
            if (actor.done or actor.cancelled) continue;
            actor.position = integrations.positionOr(null, actor.id, actor.position);

            if (actor.slot == null) {
                const found = world.find(actor.position, 10, null) orelse continue;
                const reservation = world.reserve(sofa, found.slot, actor.id, 40, null) catch continue;
                actor.slot = found.slot;
                held[i] = reservation;
                actor.action = try scheduler.submit(.{
                    .id = "sit",
                    .owner = actor.id,
                    .duration_ticks = 8,
                });
                _ = integrations.requestMove(null, actor.id, found.position);
            }

            const destination = try world.slotPosition(sofa, actor.slot.?);
            stepToward(&actor.position, destination);

            var scene = Scene{ .position = actor.position, .world = &world, .sofa = sofa };
            const query = interactions.Query{
                .actor = actor.id,
                .distance = distanceTo,
                .context = &scene,
            };
            if (actor.session == null and interaction_system.availability(actor.slot.?, "sit", query) == .available) {
                actor.session = try interaction_system.begin(actor.id, actor.slot.?, "sit", query);
            }
        }

        interaction_system.tick(1);
        scheduler.tick(1);
        world.tick(1);

        for (&actors, 0..) |*actor, i| {
            if (actor.done or actor.cancelled) continue;
            const session = actor.session orelse continue;
            if (interaction_system.status(session) != .completed) continue;
            if (held[i]) |reservation| _ = world.release(reservation);
            held[i] = null;
            actor.done = true;
            seated += 1;
        }
    }

    if (seated != 3 or cancelled != 1) return error.UnexpectedNpcDemo;
    std.debug.print("seated={d} cancelled={d}\n", .{ seated, cancelled });
}
