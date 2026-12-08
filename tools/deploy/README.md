# tools/deploy

`tts_deploy.py` pushes `build/mod/global.lua` into the game currently loaded in
Tabletop Simulator, through the External Editor API (audit section 3, D4/D5):

    make build
    make deploy                       # or: python3 tools/deploy/tts_deploy.py
    python3 tools/deploy/tts_deploy.py --dry-run

Rules it enforces: loopback targets only (`127.0.0.1` or `::1`), messages 0
and 1 only (never 3, Execute Lua Code), Global script only, existing Global UI
kept, and it refuses to replace a non-empty Global script that a MeepleMesh
build did not write (unless `--allow-replace`).

Controller block: Save & Play ignores objects without a script (#92), so give
a fresh block the one line `-- MeepleMesh controller` first (right-click >
Scripting > Scripting Editor > Save & Play), then `make deploy-controller`
(optionally `OBJECT_GUID=<guid>`). If the block is missing the tool says so
and sends nothing.

**Status: mocked.** Tested only against a fake local server
(`tests/tools/test_deploy.py`); not yet run against real TTS (needs the
owner's machine, audit probes P08/M7). Manual paste fallback and full steps:
[docs/developer/building.md](../../docs/developer/building.md#deploying-to-a-local-dev-save).
