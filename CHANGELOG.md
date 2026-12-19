# Changelog

## 0.1.0

- Replaced the adapted tags, attributes, and interaction surface with the Gameplay 0.1 modules: Actions, Interactions, Smart Objects, Attributes, and Effects.
- Gameplay now depends on Foundation. Attributes use Modifiers, Interactions may use Conditions, and Smart Objects use Reservations.
- Character and Navigation integrations are optional and fall back when those packages are absent.
- Added a headless NPC example, a windowed NPC example, and an integration test for reserve, interact, and cancel.
- `depend` parks a running action until the dependency completes.
- Sequence and parallel children honor conflict policies, and queued children resume when the group is free.
- A composite submit with an unknown dependency returns `error.UnknownAction` and leaves the scheduler reusable.
- `discover` reports `busy` while the actor already has a running session.
- Smart Objects copy interaction ids and animation ids, and a failed `add` rolls back reservation resources.
- Effect `clear` and bound `deinit` remove live modifiers from the attribute set. `EffectsPlugin` binds the board and inserts the attribute set when needed.
- `depend` rejects a self-dependency and a dependency cycle.
- A queued action keeps its conflict group while it waits on a dependency.
- Interaction registration rejects a duplicate id on the same target, and `begin` requires the query actor to match.
- An effect board can change more than one attribute set, and `deinit` removes every modifier it applied.
