# mod/

Entry scripts for the TTS targets the build produces. Each `<target>.lua`
here is bundled, together with every `sdk/` (and later `adapters/`) module it
requires, into `build/mod/<target>.lua`.

| File | TTS target | Notes |
| --- | --- | --- |
| `global.lua` | Global script (editor API GUID `"-1"`) | Prints the installed version on load |

There is no `global.xml` yet: the configuration UI arrives with #4. Until
then, the deploy tool keeps whatever Global UI the dev save already has
(audit EE-7: omitting `ui` would delete it).

Entry scripts may define TTS event handlers (`onLoad`, `onSave`, ...). SDK
modules must not define globals.
