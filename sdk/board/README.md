# sdk/board

**Owns:** mapping between TTS object GUIDs and logical entities, event
suppression while scripts move objects, reconciliation of physical edits,
scripted animations and capture of human actions as proposals.

**Does not own:** which objects mean what in a given game (adapters supply the
mapping), authoritative state (`sdk/state`).

Status: empty. Planned for a later iteration.
