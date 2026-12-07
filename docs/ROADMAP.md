# Roadmap
Planning only; no dates committed. Each iteration requires a tested checkpoint, documented limitations and owner review before advancing.

1. SDK foundation: Lua modules, provider interface, configuration UI, connection test, local deployment.
2. Generic board integration: object mapping, state revisions, persistence, rulebook ingestion and manual adjudication.
3. Reference game: tic-tac-toe adapter, human/AI and AI/AI end-to-end, failure recovery.
4. Root: audit existing mods; base factions, phases, legal actions, combat and scoring; staged playtests.
5. Advanced agents: private observations, diplomacy, persistent memory, reaction queue, takeover.
6. Twilight Imperium IV: audit mod and optional AsyncTI4 reference; base game phased integration, timing windows and multiplayer tests.
7. Evaluation: automated playtesting, tournaments, replays, model comparison and usability feedback.
8. Community SDK: adapter guide, packaging, licensing review, optional Workshop release.

Cross-cutting requirements: privacy and persistence foundations begin in iteration 1–2, not deferred to iteration 5. No expansion support or full universal rules guarantee in MVP. Future backlog: additional games, coaching, voices, optional standalone frontend and external simulation; an optional built-in local model in the MeepleMesh Connector (llama.cpp's OpenAI-compatible server with a small Gemma "E4B" class model, downloaded on demand, no key needed; licences and hardware needs to be reviewed first).
