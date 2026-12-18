# gameplay

Gameplay modules for [Zengy](https://github.com/zengyengine/zengy): namespaced tags, attributes and timed effects, and interaction sessions.

The algorithm modules depend only on `std`. Import them from a tool, a dedicated server, or a game without starting a Zengy `App`. Optional plugins live in `gameplay_plugin` and target Zengy 0.4.

This package keeps the behavior of the former `gameplay-tags`, `gameplay-attributes`, and `gameplay-interaction` packages. [Foundation](https://github.com/zengyengine/foundation) Tags and Modifiers are lower-level primitives. They do not replace owner claims, tag retirement, attribute stacking, veto batches, stable save keys, or interaction holds.

| Module | Import | Needs | What it gives you |
| --- | --- | --- | --- |
| Tags | `@import("gameplay_tags")` | `std` | Owner registration, hierarchical queries, atomic changes, name-based saves |
| Attributes | `@import("gameplay_attributes")` | `std` | Bounded attributes, stacking, veto batches, timed effects, stable save keys |
| Interaction | `@import("gameplay_interaction")` | `std` | Candidates, ranking, hold sessions, validation at execution |

The facade `@import("zengy_gameplay")` re-exports the same modules.

Status: initial version (`0.1.0`). Tested with Zig `0.17.1` and the Zengy revision pinned in `build.zig.zon`. No release tag is published yet; pin the commit you fetch.

## Install

```sh
zig fetch --save=zengy_gameplay git+https://github.com/zengyengine/gameplay#c4fddb02c22e7243d09a08312891e09d15ce9ac4
```

That revision is the initial published commit. Pin a later commit explicitly when you adopt one. `build.zig.zon` of this package pins Zengy for plugin tests and the windowed example. A consumer that only imports the algorithm modules does not need that SDK dependency.

`build.zig` of your project:

```zig
const gameplay = b.dependency("zengy_gameplay", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("gameplay_tags", gameplay.module("gameplay_tags"));
exe.root_module.addImport("gameplay_attributes", gameplay.module("gameplay_attributes"));
exe.root_module.addImport("gameplay_interaction", gameplay.module("gameplay_interaction"));
exe.root_module.addImport("zengy_gameplay", gameplay.module("zengy_gameplay"));
// optional, requires the package's Zengy dependency to resolve:
exe.root_module.addImport("gameplay_plugin", gameplay.module("gameplay_plugin"));
```

Your project must use the same Zengy SDK revision as the plugin module. The plugin is built against the Zengy dependency declared by this package.

Use `gameplay_tags`, not Foundation `@import("tags")`, when you need gameplay owners, retirement, and the 512-tag bitset.

## Quick start

```zig
const gameplay_tags = @import("gameplay_tags");
const gameplay_attributes = @import("gameplay_attributes");
const gameplay_interaction = @import("gameplay_interaction");

var registry = gameplay_tags.TagRegistry.init(allocator);
defer registry.deinit();
_ = try registry.register(1, "character.state.stunned");

var store = gameplay_attributes.AttributeStore.init(allocator);
defer store.deinit();
const speed = try store.defineAttribute("character.speed", .{ .min = 0, .max = 20, .default = 5 });
try store.setBase(1, speed, 6, null);

const chosen = gameplay_interaction.candidates.best(candidates, 1);
```

Optional Zengy plugins, registered explicitly:

```zig
const gameplay_plugin = @import("gameplay_plugin");

try app.addPlugin(gameplay_plugin.TagsPlugin);         // TagRegistry, ChangeQueue, GameplayTags
try app.addPlugin(gameplay_plugin.AttributesPlugin);   // AttributeStore and despawn cleanup
try app.addPlugin(gameplay_plugin.InteractionPlugin);  // InteractionController
```

Plugins are never registered implicitly. After `app.initialize()`, read the resources with `app.resources.get`. Call `flushChanges` and `flushEvents` at one boundary per frame. The game calls `InteractionController.tick` itself.

`registerModule` remains available for the same resources:

```zig
try app.registerModule(gameplay_plugin.tagsModule());
try app.registerModule(gameplay_plugin.attributesModule());
try app.registerModule(gameplay_plugin.interactionModule());
```

Use either the plugin or the module descriptor for a given resource, not both.

## Tags (`gameplay_tags`)

Names are namespaced with dots, for example `character.state.stunned`. Input is normalized to lowercase before it is stored. Malformed names are rejected.

| Concept | Behavior |
| --- | --- |
| Registry | Owns names, implicit ancestors, and owner claims. Registering `state.dead` also creates `state`. |
| Owners | `u64` ids chosen by the game. The same owner registering the same name is idempotent. A shared name retires only after the last claim is removed. |
| Entity tags | A `TagSet` bitset. The registry never stores entity handles. |
| Queries | Built once from names. An unknown name is an error and never creates a tag. |

| Limit | Value |
| --- | --- |
| `max_tags` | 512 |
| `max_claims` | 4096 |
| `max_name_len` | 128 |
| `max_segment_len` | 32 |

```zig
const owner: u64 = 1;
_ = try registry.register(owner, "character.state.stunned");

const query = try registry.query(.{
    .any = &.{"character.state"},
    .none = &.{"character.state.dead"},
    .hierarchical = true,
});

var set = gameplay_tags.TagSet{};
var added = gameplay_tags.TagSet{};
added.set(try registry.resolve("character.state.stunned"));
const result = try registry.applyChanges(&set, .{ .add = added });
if (registry.matches(set, query)) { /* the entity matches */ }
```

`applyChanges` is atomic. A batch with a conflicting or retired entry changes nothing. Retired names can still be removed from existing sets, and registering them again reactivates the same id.

Systems that edit tags push a `ChangeRecord` into `ChangeQueue`. `flushChanges` posts one `gameplay.tags.changed` event per real change. If posting fails partway, the queue is kept.

`serialization.encode` writes sorted names joined by commas. `serialization.decode` takes an `UnknownPolicy`:

- `reject` fails when a name is not registered.
- `retain` keeps unknown names in `Decoded.retained` so they survive a round trip.

## Attributes (`gameplay_attributes`)

The package has no health, mana, or other policy. A game defines its own attributes.

| Concept | Behavior |
| --- | --- |
| Attribute | A name plus `Bounds { min, max, default }`. The base value is stored raw. The effective value is clamped. |
| Subject | A nonzero `u64`, usually `EntityHandle.toU64`. |
| Effect | One modifier on one attribute of one subject. |
| Handle | Transient identity of one live effect. Handles are never reused. |

Effective value = clamp(override ?? ((base + sum of adds) * product of multiplies)).

1. Start from the base value and apply every `add` in insertion order.
2. Apply every `multiply` in insertion order.
3. If any `override` exists, the highest `priority` wins. Ties go to the earlier insertion.
4. Clamp to the attribute bounds.

| Policy | Same `(subject, attribute, source_key, stack_key)` |
| --- | --- |
| `independent` | Always creates a new effect. |
| `refresh` | Keeps the existing effect and resets its remaining duration. |
| `replace` | Updates operation, value, priority, and duration in place. |

```zig
const speed = try store.defineAttribute("character.speed", .{ .min = 0, .max = 20, .default = 5 });
try store.setBase(1, speed, 6, null);
_ = try store.applyEffect(.{
    .subject = 1,
    .attribute = speed,
    .operation = .add,
    .value = 3,
    .duration_s = 1,
}, null);
_ = try store.tick(1.0 / 60.0);
```

`tick` advances timed effects and removes every effect that expires in that tick together. Permanent effects use `duration_s = +inf`.

Changes go through `applyBatch(commands, veto)`. A refusal or an invalid command aborts the whole batch. Each committed change appends an event. `flushEvents` posts `gameplay.attributes.changed` and clears the queue. If posting fails partway, the queue is kept.

`serialization.save` writes `gameplay-attributes 1` with stable keys from a game-provided `KeyMap`. Runtime handles and runtime `source` subjects are never written. `serialization.load` parses the file first and applies it as one batch.

Conditional effects, such as "only while stunned", stay in the game: read the tag check, then issue `apply_effect` or `cancel_effect`. Attributes do not depend on tags.

| Limit | Value |
| --- | --- |
| `max_attributes` | 64 |
| `max_effects` | 4096 |
| `max_subjects` | 4096 |
| `max_magnitude` | 1e9 |
| `max_multiplier` | 1e3 |
| `max_name_len` | 64 |

`AttributesPlugin` installs a despawn observer. Destroying an entity drops its base values and effects in the same frame, and clears runtime `source` values that pointed at it.

## Interaction (`gameplay_interaction`)

The package has no physics, input, or UI dependency. Visibility, input mapping, and prompt display are game-owned.

| Concept | Behavior |
| --- | --- |
| Candidate | One possible target: subject, prompt, range, distance, priority, layers, enabled, visibility. |
| Eligibility | Enabled, layer mask, finite range, then visibility when required. |
| Ranking | Higher priority, then nearer, then lower subject. |
| Controller | One session per input slot, up to 4. |

Selecting a candidate never mutates game state. `begin` checks the slot, the candidate, duplicate claims, existence, range, and `validate`. An instant interaction then runs `execute`. A positive hold starts a session. Completion repeats existence, range, and `validate` before `execute`. `release` and `cancel` stop a hold without executing.

```zig
var controller = gameplay_interaction.Controller{};
const target = gameplay_interaction.candidates.best(buffer.slice(), layer_mask) orelse return;
const result = try controller.begin(0, target, .{ .prompt_id = target.prompt_id, .hold_s = 0.5 }, origin, layer_mask, .{
    .context = &game,
    .distance_to = distanceTo,
    .validate = validate,
    .execute = execute,
});
```

The picking adapter lives in the plugin because it reads the SDK `Interactable` component:

```zig
try gameplay_plugin.picking_adapter.fromHits(&app.world, hits, origin, visibility, &buffer);
```

Only `world_3d` and `custom` hits are considered. Dead entities and entities without `Interactable` are skipped. If line of sight is required and no `VisibilityProvider` answers, the candidate fails closed. More than 32 candidates returns `error.CapacityExceeded` and keeps the candidates that fit.

| Limit | Value |
| --- | --- |
| `max_instigators` | 4 slots |
| `max_candidates` | 32 per query |

## Examples

```sh
zig build run-example-tags
zig build run-example-attributes
zig build run-example-interaction
zig build run-examples
```

The windowed interaction example needs SDL3, the desktop Zengy profile, and wgpu-native:

```sh
# from a Zengy checkout
python3 tools/wgpu/install_wgpu.py --output .deps/wgpu-native

zig build run-example-interaction-visual -Dwgpu-root=/absolute/path/to/.deps/wgpu-native
zig build run-examples-visual -Dwgpu-root=/absolute/path/to/.deps/wgpu-native
```

When this repository sits next to a Zengy checkout at `../../..`, the default `wgpu-root` points at that checkout's `.deps/wgpu-native`. Pass `-Dwgpu-root` otherwise. Escape or the close button ends the window. `ZENGY_EXAMPLE_FRAMES=12` exits after 12 frames.

| Example | What it shows |
| --- | --- |
| Tags | Owned registration, a hierarchical query, and a name-based save |
| Attributes | A timed add effect and the value after it expires |
| Interaction | Ranking, a hold, and execution only after validation |
| Interaction visual | Hover ranking. Click uses the door. Hold uses the chest or the NPC. |

Tags and Attributes stay headless because they are data and evaluation.

## Tests

```sh
zig build test --summary all
zig build test -Doptimize=ReleaseSafe --summary all
zig build test-plugin
zig build bench
```

`zig build test` runs the unit tests and the headless examples. Plugin tests run when the Zengy dependency resolves. The benchmark reports nanoseconds per tag operation in ReleaseFast.

The tests cover the original package behavior: owner retirement, atomic tag batches, name-based tag saves, stacking, veto rollback, timed expiry, stable attribute keys, hold cancellation, picking visibility, and plugin lifecycle.

## Limits and notes

- Tag reflection is not supported. Saves use names.
- Tag and attribute events are delivered only when the flush helpers run.
- Attributes do not gate effects on tags. The game issues the command after its own check.
- Interaction slots are local indices. Networking is out of scope.
- Prompt text, icons, and layout belong to the game.
- Licensed under the MIT License (see `LICENSE`).
