# sdk/host

**Owns:** the MeepleMesh host core that any TTS script can run: the host
panel and its sections, the "Connect a model" flow, update checks, seats and
players, the agent queue loop (a provider per AI seat, queueing the decisions
the game waits for) and the save rules (`onSave`/`onLoad` script state).

**Does not own:** where the panel is drawn (`sdk/ui/target.lua`), the game
(a game mode the entry script passes in), TTS event handlers (only `mod/`
entry scripts define globals).

Status: issue #66, unit tests **mocked**. Two hosts use it:

| Host | Entry | Game mode | UI target |
| --- | --- | --- | --- |
| Global script (games built for MeepleMesh) | `mod/global.lua` | tic-tac-toe (defined in the entry) | `global_owned` (pasted `mod/global.xml`) |
| Controller object beside an existing mod | `mod/controller.lua` | `generic` (`generic_mode.lua`) | `global_merge` or `object` (UNVERIFIED, P12) |

| File | Role |
| --- | --- |
| `runtime.lua` | The core: `on_load`, `on_save`, player events, object events, UI handlers; game mode contract in its header |
| `save.lua` | script_state rules shared by both hosts: persist envelope, secret scan, newer saves kept untouched, last good text on failure, host-only warnings |
| `generic_mode.lua` | Game mode for an existing mod: the sandbox adapter (`sdk/sandbox/adapter.lua`), TTS colours as seats, no rules |
