# adapters/

Game-specific code: rules, legal actions, observations and board mapping for
one game each, implementing the adapter contract in `docs/ARCHITECTURE.md`.
`adapters/tictactoe/` is the reference adapter (#10); see
[docs/developer/adapters.md](../docs/developer/adapters.md). Planned:
`adapters/root/`, `adapters/ti4/`.

Adapters may `require("sdk.*")`; `sdk/` must never require an adapter.
Never commit rulebook text, Workshop assets or copyrighted images here.

Status: tic-tac-toe implemented in iteration 3 and tested with mocks (unit
specs under `tests/spec/adapters/` and the headless harness, `make
harness`); not yet played in TTS.
