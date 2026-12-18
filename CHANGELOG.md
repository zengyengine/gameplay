# Changelog

## 0.1.0

- Replaced the adapted tags, attributes, and interaction surface with the Gameplay 0.1 modules: Actions, Interactions, Smart Objects, Attributes, and Effects.
- Gameplay now depends on Foundation. Attributes use Modifiers, Interactions may use Conditions, and Smart Objects use Reservations.
- Character and Navigation integrations are optional and fall back when those packages are absent.
- Added a headless NPC example, a windowed NPC example, and an integration test for reserve, interact, and cancel.
