# Architecture and product design
## Decisions
TTS host Lua is authoritative; board objects are a projection of versioned logical state. Use existing mod scripts where feasible; audit before reuse. No mandatory AsyncTI4 or external state server. HTTP inference via TTS WebRequest; verify endpoint access and API behavior on stable and beta before committing to features. Optional local proxy for credentials, provider translation or long-running requests. Native MCP is a development option, not a runtime dependency.

## Modules
- sdk/state: canonical entities, revisions, event log, transactions, RNG, snapshots.
- sdk/agents: isolated seat sessions, decision queue, timeouts, retries, cancellation, bounded memory, provider routing.
- sdk/providers: OpenAI-compatible chat completions first; local/custom and OpenRouter; native provider adapters later. Validate structured outputs; fallback JSON for models without tool calls.
- sdk/ui: endpoint/model configuration, per-seat human/AI assignment, connection test, difficulty, pause/resume, status, diplomacy.
- sdk/board: GUID-to-entity mapping, event suppression, reconciliation, scripted animations, human action capture.
- sdk/security: seat-scoped observations and permissions; no arbitrary Lua execution; untrusted rulebook/chat content; secrets never in saves, logs or source.
- adapters/reference, adapters/root, adapters/ti4: game-specific mechanics and mapping.
- tools: local build/injection, external editor bridge, test harness.
## Adapter contract (conceptual Lua API)
observe(seat), legalActions(seat), validate(seat, action, revision), apply(action), pendingDecisions(), rules(topic, seat), victory(), serialize(), restore(snapshot), reconcileBoard(). Include capabilities for manual adjudication, chance, simultaneous decisions and reactions. Actions carry stable IDs, parameters, actor and expected revision. Reject stale/illegal actions without mutation; idempotency keys prevent duplicates. Never expose full state to agents. Human physical edits are proposals; reject/reconcile or explicitly adjudicate. Only one authoritative mutation at a time.
## Agent lifecycle
Observe -> plan -> structured action -> validate -> commit -> animate -> next decision. Handle nested reactions, private/public negotiation and bounded decision budgets. Persist strategic summaries, commitments and seat histories; do not persist credentials. Retry invalid output with feedback; pause for human adjudication on exhaustion. Save pending decisions but invalidate in-flight requests on restore.
## Compatibility tiers
1. Experimental generic mode: rulebook + mapped objects, human adjudication.
2. Semantic adapter: faction actions, zones, turn progression and visibility.
3. Deterministic rules: full validation, resolution, optional simulation. Never claim complete support without tests.
## Game scope
Reference game: tic-tac-toe (proposed). Root base game first: Cats, Eyrie, Alliance, Vagabond; faction phases, rule, battle, crafting, cards, scoring. TI4 base game next: strategy/action/status/agenda phases, movement, combat, production, tech, objectives, transactions, timing windows. Expansions later. Other candidates: Catan, Dune Imperium, Scythe, Diplomacy, Terraforming Mars, Wingspan, Hanabi.
## UX
Host configuration panel with endpoint, model, optional credential proxy, per-seat assignments, reasoning budgets and test connection. Public/private chat, agent status, pause, manual override, takeover, replay and spectator mode. Human plays on existing 3D board.
## Security and limits
Host is trusted; TTS save files and host scripts are not a security boundary against a malicious host. Enforce agent information isolation at request construction. No secrets in public repo or saves. Verify multiplayer visibility. Rulebooks/assets remain user-provided or licensed; no copyrighted Workshop asset redistribution. Audit licenses before integration. Benchmark local inference latency rather than promising performance.

## Version and update discovery
Embed installed build version and channel. Settings shows installed version, last check and independent GitHub/Workshop update status. Check public release metadata on load with caching, opt-out and manual refresh. Notify nonintrusively and link to the appropriate release; never replace an active save or execute downloaded scripts automatically. Workshop checks require a published item ID and verified metadata; distinguish timestamp-only updates from semantic versions. GitHub and Workshop may publish at different times. Network failures must not interrupt gameplay. See issue #33 and release pipeline #32.
