# sdk/sandbox

**Owns:** generic mode (issue #64): reading an existing TTS table into plain
records, describing objects in words, short stable handles instead of GUIDs,
and each seat's privacy-filtered view. Works with any game and needs no
adapter, mapping file or vision model.

**Does not own:** game rules (none are required), prompt building and leak
checks (`sdk/security/observation.lua`), the decision queue (`sdk/agents`),
physical actions (#16, not yet implemented), Global event wiring
(`mod/global.lua`, a later step with #16).

Status: #14 and #15, unit tests **mocked** with a fake table
(`tests/fixtures/fake_table.lua`). Nothing here has run in TTS; the TTS API
names that are not in the audit are marked UNVERIFIED in `reader.lua`.

| File | Role |
| --- | --- |
| `reader.lua` | Live objects -> plain records via an injected api (`objects`, `hand_colors`, `hand_objects`); every getter in a pcall; `live_api()` for real TTS |
| `handles.lua` | Short stable handles (`soldier_3`, `unknown_token_4`) over `sdk/board/registry`; rebind on GUID change; serialize/restore; unnamed count |
| `describe.lua` | One bounded description per object (name, description, tags, type, face-down, stack count, contents count, tint, optional label); location in words; bounded area listing |
| `observe.lua` | One seat's view: public objects, own hand in full, other hands as counts, hidden zones left out, face-down objects and container contents hidden |
| `adapter.lua` | The generic adapter: `observe(seat)` + `apply` stub; no `legalActions`, no `validate` |

## Visibility rules (observe.lua)

* Public objects: full metadata.
* The seat's own hand: in full (even cards flagged face down).
* Another seat's hand: a count only.
* Hidden zones: left out entirely, unless a caller-supplied private area
  marks the zone as owned by the seat.
* Caller-supplied private areas (the optional mapping, #61): full for the
  owner, a count (or nothing, `show_count = false`) for everyone else.
* Face-down cards and tiles outside the own hand: "face-down card" with a
  name-free handle; a face-down deck keeps its own name.
* Deck and bag contents: a count only, never the entries' names.
* Whose turn: the host-set active seat, else "unknown".

## Handles and privacy

A handle carries the object's name only if the object was public when first
seen; otherwise it is built from the type (`card_7`). An object that later
becomes hidden is shown under `handles:opaque(guid)`, which is always
name-free. Both resolve back to the GUID with `handles:resolve(handle)`. So
handles never carry a private name into a prompt or the save.

## Limitations

* Every TTS call is mocked; see the UNVERIFIED list in `reader.lua`.
* If TTS assigns new GUIDs on load (audit OBJ-5, unverified), restored
  handles point at dead GUIDs and the objects get new handles; `prune`
  releases the old ones.
* `apply` is a stub that returns `false, "not implemented"` until #16, so a
  queue decision with this adapter waits for a human.
