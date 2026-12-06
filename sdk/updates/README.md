# sdk/updates

**Owns:** update checks and notices (#33): GitHub Releases comparison, the
optional (off, unverified) Steam Workshop interface, throttling, cache,
dismiss/snooze/opt-out, and a host-panel section.

**Does not own:** the host panel itself (`sdk/ui`), the installed version
(`sdk/version.lua`, build-injected), releases (`docs/developer/releasing.md`).

| Module | What | TTS globals |
| --- | --- | --- |
| `github.lua` | Endpoints, response classification (offline, rate limit, 404, malformed), release parsing | none |
| `workshop.lua` | Interface only: item id rule, semver-vs-timestamp compare; endpoint unverified, item id empty | none |
| `checker.lua` | Checks, cache, throttle, back-off, notice model, saved state | `WebRequest`, `JSON` (injectable) |
| `panel_section.lua` | Section table for `controller:add_section{...}` | none |
| `section.xml` | XML fragment for the section (copied into `mod/global.xml`; keep the two in step) | n/a |

Design and wiring: [docs/developer/update-checks.md](../../docs/developer/update-checks.md).
Never downloads, executes or replaces anything.
