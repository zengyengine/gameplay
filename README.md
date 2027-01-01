# gameplay

Gameplay modules for [Zengy](https://github.com/zengyengine/zengy): actions, interactions, smart objects, attributes, and effects.

The algorithm modules depend on [Foundation](https://github.com/zengyengine/foundation) and can run without starting a Zengy `App`. Optional plugins live in `gameplay_plugin` and target Zengy 0.5. Gameplay does not require Visual, Character, or Navigation.

| Module | Import | Needs | What it gives you |
| --- | --- | --- | --- |
| Actions | `@import("actions")` | `std` | Lifecycle, progress, cancel, interrupt, dependencies, sequences, parallel work, conflict policies |
| Interactions | `@import("interactions")` | Foundation Conditions | Register, discover, filter, prioritize, execute, cancel, and report why an interaction is unavailable |
| Smart Objects | `@import("smart_objects")` | Foundation Reservations, Math, Conditions | Use slots with capacity, conditions, reservation state, and a find/reserve/release flow |
| Attributes | `@import("attributes")` | Foundation Modifiers | Game-defined numeric values evaluated through modifiers |
| Effects | `@import("effects")` | Attributes and Modifiers | Persistent or temporary changes to attributes |
| Integrations | `@import("integrations")` | Foundation Math | Optional Character and Navigation hooks that fall back when those packages are absent |

The facade `@import("zengy_gameplay")` re-exports the same modules.

Status: version (`0.1.0`). Tested with Zig `0.17.1` and the Zengy revision pinned in `build.zig.zon`. No release tag is published yet; pin the commit you fetch.

## Install

```sh
zig fetch --save=zengy_foundation git+https://github.com/zengyengine/foundation#3883f5566d9a06cc711a75c8caa65dfcd4c51d8d
zig fetch --save=zengy_gameplay git+https://github.com/zengyengine/gameplay#4b9cb05f59d115ce4c62b9fb1440d3bd3f463209
```

Those revisions are the Gameplay 0.1 bug-fix commits. The Foundation revision includes `reservations.Table.remove` and `modifiers.Value.isValid`. Pin a later commit explicitly when you adopt one. `build.zig.zon` of this package pins Foundation and pins Zengy for plugin tests and the windowed example. A consumer that only imports the algorithm modules still needs Foundation, and does not need the Zengy dependency.

`build.zig` of your project:

```zig
const foundation = b.dependency("zengy_foundation", .{ .target = target, .optimize = optimize });
const gameplay = b.dependency("zengy_gameplay", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("actions", gameplay.module("actions"));
exe.root_module.addImport("interactions", gameplay.module("interactions"));
exe.root_module.addImport("smart_objects", gameplay.module("smart_objects"));
exe.root_module.addImport("attributes", gameplay.module("attributes"));
exe.root_module.addImport("effects", gameplay.module("effects"));
exe.root_module.addImport("zengy_gameplay", gameplay.module("zengy_gameplay"));
// optional, requires the package's Zengy dependency to resolve:
exe.root_module.addImport("gameplay_plugin", gameplay.module("gameplay_plugin"));
_ = foundation;
```

`interactions` imports Foundation `conditions`. `smart_objects` imports `math`, `conditions`, and `reservations`. `attributes` imports `modifiers`. `effects` imports `attributes` and `modifiers`. The named modules already wire those imports.

Your project must use the same Zengy SDK revision as the plugin module. The plugin is built against the Zengy dependency declared by this package.

## Quick start

```zig
const actions = @import("actions");
const interactions = @import("interactions");
const smart_objects = @import("smart_objects");
const attributes = @import("attributes");

var scheduler = actions.Scheduler.init(allocator);
defer scheduler.deinit();
const open = try scheduler.submit(.{
    .id = "open",
    .owner = 1,
    .duration_ticks = 0,
});

var system = interactions.System.init(allocator);
defer system.deinit();
try system.register(1, .{
    .id = "open",
    .priority = 10,
    .max_distance = 2.5,
    .duration_ticks = 0,
});

var world = smart_objects.World.init(allocator);
defer world.deinit();
_ = try world.add(.{
    .id = "sofa",
    .slots = &.{
        .{ .position = .{ -1, 0, 0 } },
        .{ .position = .{ 0, 0, 0 } },
        .{ .position = .{ 1, 0, 0 } },
    },
});

var set = attributes.AttributeSet.init(allocator);
defer set.deinit();
try set.define("health", 100);
try set.define("speed", 5);
```

Optional Zengy plugins, registered explicitly:

```zig
const gameplay_plugin = @import("gameplay_plugin");

try app.addPlugin(gameplay_plugin.ActionsPlugin);        // inserts actions.Scheduler
try app.addPlugin(gameplay_plugin.InteractionsPlugin);   // inserts interactions.System
try app.addPlugin(gameplay_plugin.SmartObjectsPlugin);   // inserts smart_objects.World
try app.addPlugin(gameplay_plugin.AttributesPlugin);     // inserts attributes.AttributeSet
try app.addPlugin(gameplay_plugin.EffectsPlugin);        // inserts effects.Board bound to the attribute set
```

Plugins are never registered implicitly. Plugin ids are `zengy.gameplay.actions`, `zengy.gameplay.interactions`, `zengy.gameplay.smart_objects`, `zengy.gameplay.attributes`, and `zengy.gameplay.effects`. `EffectsPlugin` inserts `attributes.AttributeSet` when it is missing and binds the board to that set, so the board can be registered before `AttributesPlugin`. After `app.initialize()`, read the resources with `app.resources.get`. The game ticks the scheduler, interaction system, smart-object world, and effect board itself.

## Actions (`actions`)

An action moves through `pending`, `running`, `completed`, `failed`, and `cancelled`.

| Call | Behavior |
| --- | --- |
| `submit` | Starts the action unless a dependency, precondition, or conflict blocks it |
| `submitSequence` | Runs child actions in order |
| `submitParallel` | Runs child actions together |
| `depend` / `Spec.depends_on` | Keeps a pending or running action waiting until the dependency completes. A running action is parked as pending. |
| `tick` | Advances running durations |
| `cancel` | Cancels a pending or running action and its children |
| `interrupt` | Cancels a running action |
| `progress` | Reports `[0, 1]` |
| `drainEvents` | Copies completion events |

Conflict policies apply to the same owner and a non-zero `conflict_group`:

| Policy | Behavior |
| --- | --- |
| `.reject` | The new action fails |
| `.interrupt` | The busy action is cancelled and the new action starts |
| `.queue` | The new action stays pending until the group is free |

A duration of `0` completes as soon as the action starts. A failed precondition marks the action `failed`. Sequence and parallel children use the same conflict policies as submitted actions. A queued child stays pending until its conflict group is free. Once that group is free, the queued action keeps the group while it waits on a dependency. `depend` accepts a pending or running action. A completed, failed, or cancelled action returns `error.InvalidState`. A self-dependency or a dependency cycle also returns `error.InvalidState`. A failed or cancelled dependency fails the child.

## Interactions (`interactions`)

Players and NPCs use the same registry. The caller supplies distance, so the module does not read keyboard, mouse, UI, or a physics provider.

```zig
const found = try system.discover(allocator, query);
defer allocator.free(found);
const session = try system.begin(actor, target, "open", query);
system.tick(1);
_ = system.cancel(session);
```

`discover` returns available offers first, then higher priority, then shorter distance. Unavailable offers stay in the list with a reason: `too_far`, `condition_failed`, `busy`, `unknown`, or `cancelled`.

A condition is evaluated only when `Query.conditions` is present. If an interaction declares a condition and the context is absent, the interaction is unavailable. One actor may run one session at a time. While that session is running, `discover` and `availability` report `busy`. `register` rejects a second copy of the same id on the same target. `begin` requires `query.actor` to match the actor that starts the session.

## Smart Objects (`smart_objects`)

Each slot stores a relative position, capacity, optional condition, interaction ids, an animation id, reservation state, and a desired orientation.

```zig
const found = world.find(actor_position, 4, null) orelse return;
const reservation = try world.reserve(found.object, found.slot, actor, 300, null);
// Move to found.position, then run the slot interaction.
_ = world.release(reservation);
```

The use flow is find, validate, reserve, move, use, and release. `cancelOwner` releases every reservation of that owner. Navigation and animation are optional: the world returns the destination and animation id, and the caller performs the move. Each world owns its reservation table.

When a slot declares a condition, `find` and `reserve` need a Foundation condition context. Without that context the slot is skipped or `reserve` returns `error.ConditionFailed`.

`World.add` copies the object id, each slot interaction id, and each animation id. Those copies stay valid until the world is deinitialized. Slot conditions stay borrowed and must outlive the world. Capacity `0` is rejected before any reservation resource is defined. A failed `add` removes every resource that call defined.

## Attributes (`attributes`)

The game defines attribute names and base values. `value` evaluates Foundation modifiers.

```zig
try set.define("speed", 5);
_ = try set.addModifier("speed", .{ .operation = .{ .multiply = 1.5 } });
const speed = try set.value("speed");
```

`setBase`, `base`, `hasModifier`, `removeModifier`, `removeSource`, and `tick` follow the Foundation modifier rules.

## Effects (`effects`)

An effect applies one modifier to one attribute. `duration_ticks = null` keeps the effect until `remove`. Each effect remembers the attribute set it changed, and those sets must outlive the board. `bind` records the set used by the plugin. `tick` advances that attribute set and drops expired effects. `tick` with `0` still drops effects whose modifiers were already removed. `clear` removes the live effects of one set. `deinit` removes every live modifier left by the board.

```zig
_ = try board.apply(&set, .{
    .id = "haste",
    .attribute = "speed",
    .operation = .{ .add = 2 },
    .duration_ticks = 30,
});
board.tick(&set, 1);
```

## Optional Character and Navigation

`integrations.positionOr` reads a character hook when one is supplied and otherwise returns the fallback position. `integrations.requestMove` returns false when navigation is absent or rejects the request. Gameplay keeps working in both cases.

## Examples

Headless examples print one line and exit:

```sh
zig build run-example-actions
zig build run-example-interactions
zig build run-example-smart-objects
zig build run-example-attributes
zig build run-example-effects
zig build run-example-npc
zig build run-examples
```

The NPC example places one character and several NPCs around a sofa. They locate slots, reserve them, sit, and one actor cancels so another can use the freed slot. Character and Navigation packages are not required.

The windowed example needs SDL3, the desktop Zengy profile, and wgpu-native:

```sh
zig build run-example-npc-visual -Dwgpu-root=/absolute/path/to/.deps/wgpu-native -Dwith-zengy=true
```

Escape or the close button ends the window. `ZENGY_EXAMPLE_FRAMES=12` exits after 12 frames.

## Tests

```sh
zig build test --summary all
zig build test-plugin -Dwith-zengy=true
```

`zig build test` runs the unit tests, the integration test, and the headless examples. The Zengy plugin and visual examples are opt-in with `-Dwith-zengy=true`; plain module imports and headless tests do not resolve the SDK.

## Limits and notes

- This version implements the Gameplay 0.1 modules: Actions, Interactions, Smart Objects, Attributes, and Effects.
- Abilities, Targeting, Inventory, Recipes, Dialogue, and Perception are outside this version.
- Interactions do not bind keys or draw prompts.
- Smart Objects do not pathfind or play animations.
- Tags stay in Foundation. This package does not ship a separate gameplay tag registry.
- Licensed under the MIT License (see `LICENSE`).
