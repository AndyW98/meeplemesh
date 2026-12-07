# Roadmap

Planning only; no dates committed. Every iteration needs a tested checkpoint, documented limitations
and owner review before it advances. All work follows the
[product intent and invariants](PRODUCT_INTENT.md): game-agnostic first, existing mods own the
table, rules are agent context, and optional enhancements never block the baseline. Priorities: P0 =
required for the iteration, P1 = should land in the iteration (may run in parallel), P2 = optional.

## Completed

1. **SDK foundation** (v1.0.0): Lua modules, provider interface, host configuration UI, connection
   test, Connector, local deployment, CI and releases.
2. **Board integration** (v1.1.0): MeepleMesh bookkeeping state, revisions and event log; board
   object mapping; persistence; rulebook excerpts; manual adjudication.
3. **Reference game** (v1.2.0–v1.4.0, including 3.1/3.2 fixes): an *optional* tic-tac-toe adapter,
   human vs AI and AI vs AI, failure handling. Remaining: **#11** real-TTS end-to-end checks. Tic-tac-toe
   stays an optional example and is not expanded into a required framework.

## Iteration 4: generic foundation and first Root compatibility test

Epic **#63**. Root is the **first compatibility test** of the generic system, not a Root implementation.

| Priority | Issue | Work | Depends on |
| --- | --- | --- | --- |
| P0 | #64 | Codify the architectural invariants | — |
| P0 | #62 | Align docs, contracts and agent instructions | #64 |
| P0 | #65 | API-key lifecycle and Connector security audit; fix critical/high findings before further distribution | — (does not block independent safe development) |
| P0 | #13 | Root Workshop mod audit and object metadata census (informs design; **not** a gate for the baseline) | probe written here, run on the owner's TTS machine |
| P0 | #14 | Generic object descriptors and stable handles | — |
| P0 | #15 | Privacy-safe seat observations | #14 |
| P0 | #16 | Generic physical actions, disputes and "ask a question" | #14, #15 |
| P0 | #66 | Run MeepleMesh alongside a mod's own Global script (object-hosted controller) | needs a TTS probe; blocks #17 |
| P0 | #17 | Root **no-adapter, no-mapping** baseline playtest; optional enhanced comparison afterwards | #14–#16, #66 |
| P1 | #56, #57, #58 | Host-panel usability fixes (code shipped in v1.3.0; in-game verification) | — |
| P1 | #67 | PDF rulebooks as agent context | — |
| P2 | #61 | Optional per-mod mapping and one-time labelling; never required, scheduled after the baseline works | #17 baseline |

## Iteration 5: generic multiplayer interaction and ergonomics

P1: **#20** pause, takeover, spectator and manual override; **#19** bounded memory and
interruption/reaction handling; **#18** public/private diplomacy through generic messaging. All of
it is reusable across games, with no Root-specific behaviour.

## Iteration 6: TI4 complexity and scalability test

P1: **#21** Workshop audit, then **#22** setup and phases, **#23** movement, production and combat,
**#24** technology, objectives, trade and agenda, **#25** long six-seat sessions. These are
**tests of the same generic SDK**, not implementations of TI4 rules. Gaps become generic SDK
capabilities.

## Iteration 7: generic evaluation and regression

P1: **#26** reusable playtest and regression harness, **#27** model and action-trace metrics,
**#28** human and agent usability trials across unfamiliar games. Earlier iterations still add
regression tests as they go; this iteration consolidates evaluation.

## Iteration 8: documentation and optional distribution

P1: **#29** game-agnostic SDK and optional integration docs, **#30** packaging and licence review,
**#31** optional Workshop release, only after owner approval. **#65** and any unresolved high
finding gate distribution.

## Cross-cutting requirements

- Privacy, credential safety and secret-safe persistence apply from the start; they are never
  deferred.
- No expansion support and no universal rules guarantee in the MVP.
- Future backlog: additional evaluation games, coaching, voices, an optional standalone frontend,
  external simulation, and an optional built-in local model in the Connector (llama.cpp's
  OpenAI-compatible server with a small Gemma "E4B" class model, downloaded on demand, no key
  needed; licences and hardware needs to be reviewed first).
