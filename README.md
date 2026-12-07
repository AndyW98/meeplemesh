# MeepleMesh
AI players for Tabletop Simulator: give an AI a seat at (almost) any existing TTS game. Any game. Any model. Never an empty seat.

> **Product intent:** MeepleMesh is a **game-agnostic AI seat** at an existing TTS table, not a rules engine. The existing Workshop mod owns the physical table; the AI reads the rules you provide, observes the table through a private seat view, and plays with generic physical actions that players can dispute. Read the [product intent and architectural invariants](docs/PRODUCT_INTENT.md).

**Status:** v1.4 is released. It includes the SDK, the host panel, the MeepleMesh Connector and an optional tic-tac-toe reference game. Iteration 4 adds a generic mode: a controller object joins an existing mod, reads the table, gives each AI seat a private view and lets it make physical moves that players can dispute. It is tested with mocks only; the first in-game test is an existing Root mod. Nothing has been fully verified in TTS yet: see each iteration's checkpoint.

- [Product intent and invariants](docs/PRODUCT_INTENT.md)
- [Architecture](docs/ARCHITECTURE.md)
- [Roadmap](docs/ROADMAP.md)
- [Testing](docs/TESTING.md)
- [Getting started](docs/user-guide/getting-started.md)
- [Building, testing and deploying](docs/developer/building.md)
- [Agent development instructions](AGENTS.md)

Goals: mixed human/AI seats at existing mods, private seat observations, rules from documents, human dispute and correction, save/resume, local and cloud models, protected API keys. No mandatory game adapter, mapping file, vision model or external game server. Optional credential proxy (the Connector) for hosted providers. Existing Workshop mods are used in place, never redistributed.
