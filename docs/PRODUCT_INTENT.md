# Product intent and architectural invariants

This page is the **canonical statement** of what MeepleMesh is. README, roadmap, architecture and
agent instructions link here. If anything in the repository contradicts this page, this page wins
and the other document is a bug (issue #64, owner decision 2026-12-07).

## What MeepleMesh is

MeepleMesh gives an AI **a seat at an existing Tabletop Simulator table**. The AI observes the
table, consults the rules the players provide (an uploaded rulebook, pasted text, guidance from
the host and players), reasons about legal and strategic moves, and plays through a **generic set
of physical TTS interactions**, the way a human would.

MeepleMesh is **not** a framework for recreating each game's rules as executable code.

## Non-negotiable invariants

1. **Game-agnostic by default.** The core SDK, observation and action interfaces must work with
   unfamiliar TTS games, not just Root or Twilight Imperium 4.
2. **TTS and the existing mod own the physical table.** MeepleMesh reads the mod's objects and
   state. It does not replace the board with a parallel, game-specific state machine. MeepleMesh's
   own bookkeeping (revisions, pending decisions, disputes, event log) tracks *its* actions, not the
   game's rules.
3. **Rules are agent context, not a required rules engine.** Rulebooks and player guidance are
   reference material that models interpret. There is no mandatory per-game `legalActions`,
   `validate`, phase model, scoring or victory code.
4. **Generic physical actions.** Inspect, move, rotate, flip, draw, play, group, use containers,
   press permitted controls, pass or end the turn, and ask a question. These are limited by TTS
   technical and privacy safeguards, not by hard-coded game rules.
5. **Human adjudication.** An AI may attempt an illegal move. Players can object, and the host
   accepts, corrects or reverts it. Progress never waits for a complete legality engine.
6. **Optional enhancements stay optional.** Per-mod mapping files, labels, scripted adapters and
   vision may improve reliability. The baseline still plays best-effort with **no adapter, no
   mapping file and no vision model**. When information is missing, the AI asks.
7. **Hidden information is protected.** Seat-scoped observations and secret-safe persistence are
   mandatory, even in permissive sandbox mode.
8. **Credentials are protected.** API keys never enter saves, logs, prompts, chat, commits or
   release artifacts. Unresolved critical or high findings from the credential audit (#65) block
   further distribution.
9. **Text-only models work.** Nothing requires vision. Screenshots are at most an optional aid.

## The question every change must answer

> **Does this improve interaction with arbitrary games, or does it hard-code one game's rules?**

Game-specific code is allowed only as an **optional** enhancement. That includes adapters, the
tic-tac-toe reference game and mapping files. Nothing may depend on such code for baseline play.

## Evaluation games

- **Tic-tac-toe** is an optional reference adapter, kept as an example and a regression test. It
  shows what an adapter *can* add (rule checks, scoring); it is not the template every game must
  follow.
- **Root** (iteration 4) is the **first compatibility test** of the generic system on an existing
  Workshop mod. It is not a Root implementation project.
- **Twilight Imperium 4** (iteration 6) is a later **complexity and scalability test** of the same
  generic system. It is not a TI4 implementation project.

## Game-agnostic acceptance test

A release can claim generic support when, without a custom adapter or mandatory mapping file:

1. an unfamiliar existing Workshop mod is loaded with MeepleMesh added;
2. rules are provided as text (or PDF, see #67);
3. the AI observes the table through its seat-scoped view;
4. the AI attempts physical moves;
5. players dispute a move and the host accepts or reverts it;
6. the game continues, including after save and load;
7. no other seat's hidden information and no API key appears in prompts, chat, logs or the save.

Where object metadata is inadequate, the AI asks for clarification instead of failing silently.
Optional mappings must never quietly turn into requirements.
