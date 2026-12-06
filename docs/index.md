# MeepleMesh

Configurable AI opponents for Tabletop Simulator. Any game. Any model. Never an empty seat.

!!! note "Status: planning"
    No playable implementation yet. Pages marked **planned** describe intended behaviour.

The mod hosts authoritative game state and agent orchestration in Lua, with direct configurable
inference endpoints. Root and Twilight Imperium IV are initial flagship integrations; a small
reference game proves the SDK first. Existing Workshop mods are adapted locally, not redistributed
without permission.

- [Architecture](ARCHITECTURE.md)
- [Roadmap](ROADMAP.md)
- [Testing](TESTING.md)
- [Building, testing and deploying](developer/building.md)
- [Install](user-guide/install.md)
- [Test and coverage reports](reports/index.md)
- [Agent development instructions](https://github.com/AndyW98/meeplemesh/blob/main/AGENTS.md)

Goals: mixed human/AI seats, private observations, diplomacy, save/resume, local and cloud models,
reusable game adapters. No mandatory external game server. Optional credential proxy for hosted
providers.
