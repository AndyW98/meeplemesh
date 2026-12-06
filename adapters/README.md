# adapters/

Game-specific code: rules, legal actions, observations and board mapping for
one game each, implementing the adapter contract in `docs/ARCHITECTURE.md`.
Planned: `adapters/reference/` (tic-tac-toe), `adapters/root/`,
`adapters/ti4/`.

Adapters may `require("sdk.*")`; `sdk/` must never require an adapter.
Never commit rulebook text, Workshop assets or copyrighted images here.

Status: empty in iteration 1.
