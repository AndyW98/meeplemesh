# sdk/ui

**Owns:** host-only configuration UI: endpoint and model settings, per-seat
human/AI assignment, connection test, difficulty, pause/resume, status and the
version/about display.

**Does not own:** provider logic (`sdk/providers`), secret storage
(`sdk/security`).

Status: host configuration panel implemented by #4. Pause/resume, agent
status and diplomacy come later.

| Module | What | TTS globals |
| --- | --- | --- |
| `host_config.lua` | Config model: connection modes (`local`, `connector`, `custom`), presets, URL/model/timeout validation, per-seat settings, `can_start`, saved (non-secret) form | none |
| `seats.lua` | Seat list (TTS colours or an adapter list), occupancy from seated players, conflict descriptions | none |
| `host_panel.lua` | Controller: routes XML events (host only), renders a diff of attribute updates, non-blocking connection test, memory-only key (off by default), section hook for #37 | none (UI adapter injected) |
| `target.lua` | Where the panel lives (#66): `global_owned` (pasted Global UI), `global_merge` (one wrapper panel added to an existing mod's Global UI, originals kept, never `UI.setXml`), `object` (the controller's own UI); updates only `mm` ids. Merge and object are UNVERIFIED (probe P12) | `UI` (global_owned); injected UI instances otherwise |
| `xml.lua` | Parses MeepleMesh's own panel XML into the `setXmlTable` element list, inlines `<Defaults>`, routes handlers to `<GUID>/<function>` | none |
| `generic_section.lua` | "Generic game" window for generic mode (#16): whose turn, Start/Pause AI, Retry, Continue, AI questions (answer field, Skip), recent AI moves (Object, Revert), allowed mod buttons, last apply error; ids `mm_gen_*` in `mod/global.xml` (a separate host-only panel, inactive in the Global install) | none |
| `connect_flow.lua` | "Connect a model" setup guide (#37): three choices, Connector steps, automatic detection and status, fills the connection from the Connector ([docs/developer/connector.md](../../docs/developer/connector.md)) | `Wait` (injectable); requests via `sdk/connector/client.lua` |

The XML is `mod/global.xml`; the TTS glue (events, `onSave`/`onLoad`) is
`mod/global.lua`. Host instructions and the manual in-game checklist:
[docs/user-guide/host-setup.md](../../docs/user-guide/host-setup.md).

## Extension point for the Connector setup flow (#37)

`controller:add_section{ owns = fn(id), on_click = fn(ctrl, player, id),
on_end_edit = fn(ctrl, player, value, id), render = fn(ctrl, desired) }`
registers a sub-panel. Its XML goes inside the reserved container
`mm_connect_slot` (shown in `connector` mode) with ids under its own prefix
(for example `mm_connect_*`). Handlers are only called for the host. A
section changes the connection with `ctrl:update_connection{ mode, base_url,
model }`, which also invalidates a running connection test.
