# tools/

Development tooling. Nothing here runs inside Tabletop Simulator.

| Path | What | Issue |
| --- | --- | --- |
| `build/bundle.py` | Bundles Lua modules into one TTS script per target and stamps version/channel | #2 |
| `build/package_release.py` | Builds the release ZIP, install notes and `SHA256SUMS.txt` | #2 (called by #32) |
| `deploy/tts_deploy.py` | Pushes the bundle into a **local dev save** over the editor API (loopback only, messages 0 and 1 only) | #2 |
| `probes/` | TTS runtime probes from the API audit | #1 |

See [docs/developer/building.md](../docs/developer/building.md).
