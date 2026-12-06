# Testing and local development
No Workshop publication required. Subscribe to a suitable mod, create a separate local save, and inject scripts into a development copy. Never overwrite the original. Use TTS external editor API (documented ports 39998/39999; verify direction and version) or verified beta MCP tooling. Keep bridge localhost-only. Test stable and beta separately; beta features optional.
## Gates
- Unit: state transitions, validation, serialization, deterministic seeded chance, visibility filtering, provider parsing.
- Integration: mock HTTP, timeout, malformed output, stale response, duplicate events, save/resume, pause and cancellation, physical board reconciliation.
- In-game: human vs AI, AI vs AI, mixed private multiplayer, manual override, reaction windows, no private data leakage.
- Model evaluation: legal action rate, completion rate, latency, tokens/cost, win rates by faction and seat, adjudications; record model/version and seeds.
- Usability: agent-driven and human playtests; record friction and reproducible steps.
Each iteration: run relevant tests, publish a checkpoint and test report, list known gaps. No claim of successful TTS runtime testing without actual execution. Never commit saves containing credentials or proprietary assets.

TTS API findings, decisions and in-game probes: see [TTS API audit](developer/tts-api-audit.md) and [tools/probes](https://github.com/AndyW98/meeplemesh/blob/main/tools/probes/README.md).

Build, lint, unit tests, coverage, reports and local deploy: see [Building, testing and deploying](developer/building.md).
