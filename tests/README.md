# tests/

All tests here run on Linux without Tabletop Simulator. They are **mocked**
tests: they prove our code against stubs and fakes, not TTS behaviour.

| Path | Runner | What |
| --- | --- | --- |
| `spec/*_spec.lua` | busted on Lua 5.2 (`make test-lua`) | Unit tests for `sdk/`, `adapters/` and `mod/` Lua |
| `stubs/` | (loaded by specs) | Labelled mocks of the TTS API; `require("tts")` |
| `harness/` | `make harness` (and `spec/adapters/tictactoe/harness_spec.lua`) | Headless tic-tac-toe games through `mod/global.lua`: mocked TTS object world and a scripted, seeded model (#10) |
| `tools/test_*.py` | `tests/tools/run.py` (`make test-tools`) | Bundler, release packaging, deploy (fake TTS server), repo hygiene |

Adding tests:

- Lua: create `tests/spec/<area>/<module>_spec.lua` (busted finds every
  `*_spec.lua` under `tests/spec`). Modules load with their real names, e.g.
  `require("sdk.providers.openai")`, because the repo root is on the path.
- Mocks: extend `tests/stubs/tts.lua` (or add a file starting with
  `-- MOCK:`); cite the audit finding the mock imitates.
- Python tooling: add `tests/tools/test_<thing>.py` (stdlib `unittest`).

Reports (`make test`, `make coverage`) go to `build/reports/`; see
[docs/developer/building.md](../docs/developer/building.md#reports).
