# MeepleMesh
Configurable AI opponents for Tabletop Simulator. Any game. Any model. Never an empty seat.

**Status:** planning; no playable implementation yet.

The mod hosts authoritative game state and agent orchestration in Lua, with direct configurable inference endpoints. Root and Twilight Imperium IV are initial flagship integrations; a small reference game proves the SDK first. Existing Workshop mods are adapted locally, not redistributed without permission.

- [Architecture](docs/ARCHITECTURE.md)
- [Roadmap](docs/ROADMAP.md)
- [Testing](docs/TESTING.md)
- [Building, testing and deploying](docs/developer/building.md)
- [Agent development instructions](AGENTS.md)

Goals: mixed human/AI seats, private observations, diplomacy, save/resume, local and cloud models, reusable game adapters. No mandatory external game server. Optional credential proxy for hosted providers.
