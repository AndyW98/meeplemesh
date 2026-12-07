# MeepleMesh

AI players for Tabletop Simulator: give an AI a seat at (almost) any existing TTS game. Any game. Any model. Never an empty seat.

!!! abstract "Product intent"
    MeepleMesh is a **game-agnostic AI seat** at an existing TTS table, not a rules engine. Read the
    [product intent and architectural invariants](PRODUCT_INTENT.md).

!!! note "Status: first playable game, not yet checked in TTS"
    The SDK, the host panel, the MeepleMesh Connector and a reference game (tic-tac-toe) are
    released. Everything is tested outside TTS against mocked APIs; the first in-game run is
    pending. Start with [Getting started](user-guide/getting-started.md).

The existing Workshop mod owns the table. The AI reads the rules you provide, observes the table
through a private seat view, and plays with generic physical actions that players can dispute.
Root (iteration 4) and Twilight Imperium 4 (iteration 6) are **compatibility tests** of that
generic system; tic-tac-toe is an optional reference example. Existing Workshop mods are used in
place, never redistributed.

- [Architecture](ARCHITECTURE.md)
- [Roadmap](ROADMAP.md)
- [Testing](TESTING.md)
- [Building, testing and deploying](developer/building.md)
- [Getting started](user-guide/getting-started.md): install, configure and play
- [Install](user-guide/install.md)
- [Test and coverage reports](reports/index.md)
- [Agent development instructions](https://github.com/AndyW98/meeplemesh/blob/main/AGENTS.md)

Goals: mixed human/AI seats, private observations, diplomacy, save/resume, local and cloud models,
reusable game adapters. No mandatory external game server. Optional credential proxy for hosted
providers.
