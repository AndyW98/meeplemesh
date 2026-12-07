# MeepleMesh Connector

A small program that keeps cloud AI provider API keys **outside Tabletop
Simulator** and adds them to the mod's requests. It listens on `127.0.0.1`
only (default port 47326, then 47327-47329), forwards OpenAI-compatible chat
completions to the HTTPS provider configured on its own settings page, and
serves that settings page in the user's browser.

- Players: [Connect a cloud model](../docs/user-guide/connect-cloud-model.md)
- Design, endpoints, threat model, release and signing notes:
  [docs/developer/connector.md](../docs/developer/connector.md)

## Develop

Needs Go 1.24.1+ (no other tools; dependencies are in `go.mod`/`go.sum`).

```sh
make test-connector          # gofmt, go vet (linux/windows/darwin), go test, packaging tests
make connector               # build/connector/meeplemesh-connector for this computer
build/connector/meeplemesh-connector --no-browser --data-dir /tmp/mm-connector --key-store file
make release VERSION=1.2.3   # mod bundle + all six Connector assets + SHA256SUMS.txt in dist/
```

Flags: `--port N`, `--no-browser`, `--background` (used by the login item),
`--data-dir DIR`, `--key-store auto|os|file`, `--version`.

All tests use mock HTTPS upstreams (`net/http/httptest`) and in-memory or
temporary key stores; they are **mocked**, not verified against real
providers, Windows or macOS. Never put a real key in a test or commit.
