# mod/

Entry scripts for the TTS targets the build produces. Each `<target>.lua`
here is bundled, together with every `sdk/` (and later `adapters/`) module it
requires, into `build/mod/<target>.lua`.

| File | TTS target | Notes |
| --- | --- | --- |
| `global.lua` | Global script (editor API GUID `"-1"`) | Prints the installed version on load; wires the host panel (`sdk/ui`) to TTS events, `onSave`/`onLoad` and UI handlers |
| `global.xml` | Global UI | Host-only configuration panel (#4). The build copies `mod/<target>.xml` next to the bundle |

`make deploy` still keeps whatever Global UI the dev save already has (audit
EE-7: omitting `ui` would delete it). To push the panel too, run
`python3 tools/deploy/tts_deploy.py --bundle build/mod/global.lua --ui build/mod/global.xml`
after `make build`.

Entry scripts may define TTS event handlers (`onLoad`, `onSave`, ...). SDK
modules must not define globals.
