# mod/

Entry scripts for the TTS targets the build produces. Each `<target>.lua`
here is bundled, together with every `sdk/` (and later `adapters/`) module it
requires, into `build/mod/<target>.lua`.

| File | TTS target | Notes |
| --- | --- | --- |
| `global.lua` | Global script (editor API GUID `"-1"`) | For games built for MeepleMesh: the tic-tac-toe game mode plus the TTS events wired to the host core (`sdk/host/runtime.lua`) |
| `global.xml` | Global UI | Host-only configuration panel (#4). The build copies `mod/<target>.xml` next to the bundle and embeds it as `sdk.build_ui` for bundles that require that module |
| `controller.lua` | Object script of the MeepleMesh controller (#66) | For an EXISTING mod: the same host core (`sdk/host/runtime.lua`) in generic mode, its own `onSave`/`onLoad` state, the panel added beside the mod's Global UI or shown on the object (`sdk/ui/target.lua`, UNVERIFIED until probe P12). Never edits the mod's Global script or UI. Plays with the generic actions (#16) and forwards `onChat` for the players' `!object` / `!answer` commands (UNVERIFIED in an object script) |

`make deploy` still keeps whatever Global UI the dev save already has (audit
EE-7: omitting `ui` would delete it). To push the panel too, run
`python3 tools/deploy/tts_deploy.py --bundle build/mod/global.lua --ui build/mod/global.xml`
after `make build`.

Entry scripts may define TTS event handlers (`onLoad`, `onSave`, ...). SDK
modules must not define globals.
