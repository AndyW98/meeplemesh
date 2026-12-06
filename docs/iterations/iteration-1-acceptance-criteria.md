# Iteration 1 acceptance criteria (draft)

Status: **draft for owner review**. Nothing here authorizes implementation. Once approved, each
section replaces the generic acceptance criteria in its GitHub issue.

Conventions used below:

- **Verified** means it was actually run, in Tabletop Simulator (TTS) or CI, with the evidence recorded.
  **Mocked** means it ran against stubs. **Documented only** means it comes from a primary source but
  has not been run. Every claim in an audit or test report carries one of these labels.
- In-game checks need the owner's machine with TTS installed. An agent without it reports them as
  blocked and does not claim them as done.
- "Stillwater" means the setup in `AndyW98/stillwater`: `.github/workflows/{ci,release,pages}.yml`,
  `release.config.cjs` and `docs/developer/{releasing,ci-and-pages}.md`.

## Suggested order

```
#1 TTS API audit ──┬─> #2 SDK layout + build ──┬─> #3 provider ──> #5 agent queue
                   │                           ├─> #4 config UI (needs #3 for connection test)
                   │                           ├─> #32 CI + releases ──> #33 update notices (also needs #1, #4)
                   │                           └─> #34 docs site + reports on Pages (new)
```

#3, #4 and #34 can run in parallel once #2 is merged into `iteration/1`.

---

## #1 Audit TTS stable/beta APIs and local editor bridge

Deliverable: `docs/developer/tts-api-audit.md`. Every finding links to a primary source (official TTS
API docs or Knowledge Base) and states the TTS version and branch (stable or beta) it applies to,
plus a label: verified, documented only, or unverified.

- [ ] **Lua runtime:** the dialect and version TTS uses, which standard libraries are available or
      missing (`require`, `io`, `os`, `coroutine`, `string.format`), and the script size limits.
      This decides how #2 bundles modules.
- [ ] **WebRequest:** HTTP methods, custom headers (`Authorization`), JSON bodies, HTTPS, reaching
      `localhost` or LAN hosts (local models), timeouts, cancellation, response size limits,
      concurrent requests, error reporting, and whether streaming is possible. Also record which
      machine the request runs on (host or client).
- [ ] **External editor API:** ports and which side listens on each (docs mention 39998/39999;
      verify), message types (get scripts, save & play, custom messages, print/error), and whether
      it can be kept localhost-only.
- [ ] **Script injection and persistence:** Global and object scripts, `onSave`/`onLoad`,
      `script_state` size limits, and how to work on a local copy without overwriting the
      subscribed original.
- [ ] **UI and private information:** XML UI compared with object buttons; showing UI to one
      player only; whether input field values are synced to other clients or written to the save;
      private messages (`broadcastToColor` or equivalent); hand zones. List every known leak path
      (save file, chat, log, notes, network sync).
- [ ] **Secret handling decision:** where a provider key can live without being saved or synced
      (for example memory only, re-entered each session). Record the decision and the evidence for it.
- [ ] **Beta features and MCP tooling:** what exists, how it differs from stable, and whether it
      should be an optional extra or not used.
- [ ] **Probe scripts:** a small script under `tools/probes/` for each runtime claim, which the
      owner can run in a local save, with the results recorded. Anything not run stays "unverified".
- [ ] **Decisions list:** a closing summary of go/no-go findings with the issue each one feeds
      (#2–#5, #33). Blockers are listed explicitly.

## #2 Establish Lua SDK module layout and build tooling

- [ ] **Layout matching `docs/ARCHITECTURE.md`:** `sdk/{state,agents,providers,ui,board,security}`,
      `adapters/`, `tools/`, `tests/`. Each module has a README stub saying what it owns.
      `sdk/` contains no game-specific code.
- [ ] **Bundling:** if #1 confirms TTS has no `require`, a build step combines the modules into the
      script(s) TTS loads. The build is **reproducible**: the same commit and version give
      byte-identical output, and a test checks this.
- [ ] **Version stamp:** the build injects the version and release channel (needed by #32 and #33).
      Nobody edits the version in source by hand.
- [ ] **One command per task:** build, lint, test and coverage (for example `make build`,
      `make test`), all working on Linux CI without TTS installed.
- [ ] **Lint:** luacheck (or a tool chosen and justified in the PR) configured with TTS globals, so
      undefined globals fail the build.
- [ ] **Unit tests:** a test runner (for example busted) running a Lua version that matches the TTS
      dialect found in #1, with TTS API stubs under `tests/stubs/` labelled as mocks.
- [ ] **Coverage:** an HTML coverage report (for example LuaCov; confirm the HTML reporter works),
      and a test report in a format the Pages site can publish (#34).
- [ ] **Local deploy:** a script that pushes the bundle into a local development save through the
      editor API from #1. It refuses non-localhost targets and never touches the original
      subscribed mod. If the API turns out to be unusable, a documented manual fallback.
- [ ] **Never committed:** `.gitignore` excludes `dist/`, TTS saves, `.env` files, keys and
      rulebooks. A CI check fails if a `.json` save or anything that looks like a key is committed.
- [ ] **Docs:** `docs/developer/building.md` with the actual command output recorded in the PR.

## #3 Implement inference provider and mock transport

- [ ] **Provider interface:** for example `provider.request(messages, opts, callback)` returning a
      handle with `cancel()`, plus a transport layer so WebRequest and the mock can be swapped.
      Documented in `sdk/providers/README.md`.
- [ ] **OpenAI-compatible chat completions first:** base URL, model, optional key and optional
      extra headers. The docs table lists local servers and OpenRouter as **untested** until each
      is actually run.
- [ ] **Structured output:** use tool/function calls where the model supports them, otherwise parse
      JSON from the text. Validate the output against an action schema. Malformed output becomes
      a typed error and is never executed (no Lua from model output, ever).
- [ ] **Errors and retries:** errors are classified as network, timeout, 401/403, 429, 5xx,
      malformed body, empty reply or refusal. Only retriable classes are retried, with bounded
      backoff and a retry limit.
- [ ] **Connection test:** a function for #4 that returns success or failure, latency and the
      model name reported by the endpoint, without echoing the key.
- [ ] **Mock transport:** scripted replies, delays, failures and late or duplicate responses, and it
      records requests so tests can check them.
- [ ] **Secrets:** tests confirm the key never appears in logs, errors, `onSave` output or recorded
      requests shown to users.
- [ ] **Tests:** unit tests for parsing, every error class and redaction (all mocked). An optional
      manual live-endpoint check is documented and its result recorded separately.

## #4 Build host configuration and per-seat model UI

- [ ] **Host only:** non-host players can't open the panel or see its values. Checked in a local
      multiplayer session, or the check is recorded as blocked.
- [ ] **Fields:** endpoint (presets plus a custom base URL), model, key (masked if #1 shows that is
      possible), and per seat: Human, AI or Empty, a model override, reasoning or difficulty
      budget, and a timeout.
- [ ] **Connection test button:** uses #3 and doesn't block the game. Results show success,
      latency or the error class.
- [ ] **Validation:** a bad URL or missing model shows an inline error, and AI seats can't start
      with an invalid configuration.
- [ ] **Persistence:** non-secret settings survive save and load. The key follows #1's decision.
      A test inspects a saved state and confirms it contains no key.
- [ ] **Seats:** taken from TTS player colours (or a list the adapter provides). Players joining,
      leaving or switching colour are handled without corrupting assignments.
- [ ] **Version:** shows the installed version and channel (used by #33).
- [ ] **Tests:** the config model, validation and serialization are unit-tested. Rendering and
      visibility are checked in local TTS with screenshots attached to the PR, labelled as manual
      in-game checks.

## #5 Implement agent queue, timeout and isolated observations

- [ ] **Sessions and queue:** one session per seat and one authoritative decision processed at a
      time. FIFO order, with a priority slot reserved for later reaction windows.
- [ ] **Request tagging:** every request carries the seat, a decision ID, the expected state
      revision and an idempotency key. Responses that are stale, cancelled, duplicated or arrive
      after a restore are discarded without changing anything.
- [ ] **Timeouts:** configurable per decision. A late reply is ignored even if WebRequest can't be
      cancelled. After N retries the seat pauses and asks for a human decision. The queue never
      hangs.
- [ ] **Invalid actions:** retried with validation feedback, up to a bounded number of attempts.
- [ ] **Controls:** pause, resume and cancel at queue level and per seat.
- [ ] **Isolated observations:** prompts are built only from `observe(seat)`, and there is no API
      that passes the full state through. A test with a fake adapter that holds per-seat secrets
      confirms no other seat's private data appears in any prompt or log.
- [ ] **Logs:** per seat and redacted.
- [ ] **Tests:** deterministic tests with the mock transport, the fake adapter and a fake clock.
      The state revision is a minimal stub until #6 (iteration 2), and that limitation is
      documented.

## #32 Implement CI and automated semantic releases

This keeps the existing criteria and makes them concrete, following Stillwater.

- [ ] **`ci.yml`:** runs on PRs and on pushes to `main` and `iteration/**`. Runs lint, tests,
      coverage, build and a strict docs build. Uploads reports and the bundle as artifacts.
      Permissions are `contents: read`. Concurrency is per ref with in-progress runs cancelled.
- [ ] **PR title check:** the same Conventional Commits regex as Stillwater, because the squash
      title is what semantic-release reads.
- [ ] **`release.yml`:** runs on pushes to `main` (plus `workflow_dispatch`). Tests must pass, then
      semantic-release runs with `fetch-depth: 0`. Concurrency group `release`, no cancellation.
      Permissions: `contents`, `issues` and `pull-requests` set to write, nothing else.
- [ ] **Release tooling:** `package.json` (release tooling only, with pinned plugin versions) and
      `release.config.cjs` mirroring Stillwater: commit analyzer and release-notes generator using
      the conventionalcommits preset, `perf` and `revert` as patch releases, `CHANGELOG.md`, the
      `exec` plugin calling the #2 build with `${nextRelease.version}`, the `git` plugin, and
      `github` assets: the mod/SDK ZIP, `SHA256SUMS.txt` and installation notes. Tags look like
      `v${version}`.
- [ ] **Bump checks:** a dry run (`npx semantic-release --dry-run`), or commit-analyzer tests,
      shows feat → minor, fix/perf → patch, `!`/`BREAKING CHANGE` → major, and docs/test/chore →
      no release. Also checked: the iteration → main squash merge produces the highest bump.
- [ ] **Repair path:** a manual way to publish a release that is missing for an existing tag,
      like Stillwater's `repair_tag`.
- [ ] **Release contents:** CI checks the release ZIP for saves, keys and proprietary assets.
- [ ] **No Workshop publishing** in any workflow.
- [ ] **Docs:** `docs/developer/releasing.md` and `docs/developer/ci-and-pages.md`.

## #33 Add in-mod version tracking and update notifications

The existing criteria are already specific. Suggested additions:

- [ ] Add **#4** as a dependency (settings and about screen) alongside #1, #2 and #32.
- [ ] Respect GitHub's unauthenticated API rate limit (check the current figure in GitHub's docs).
      Cache results and keep at least a minimum interval between checks per host.
- [ ] Confirm the Steam Workshop metadata endpoint works without a key from a primary source and
      in a real WebRequest call before claiming support. Otherwise document the fallback and keep
      Workshop checks off.

## #34 (new) Publish documentation site and test reports to GitHub Pages

Title: `[I1] Publish documentation site and test reports to GitHub Pages`.
Depends on #2 (reports) and #32 (CI). The docs site part can start earlier.

- [ ] **MkDocs Material site:** pinned in `docs/requirements.txt`, with `mkdocs.yml` using
      `site_url` and `repo_url` from environment variables with local fallbacks, as Stillwater
      does. `strict: true`.
- [ ] **Navigation:** Home (README content), User guide (install, host setup, seat configuration,
      updating, troubleshooting; placeholders where features don't exist yet, marked as planned),
      Developer guide (architecture, building, testing, TTS API audit, releasing, CI and Pages,
      adapter contract), Product (roadmap, iteration checkpoints) and Test & coverage reports.
- [ ] **Strict build on every PR:** the `ci.yml` docs job runs `mkdocs build --strict` on PRs and
      iteration branches, catching broken links without publishing.
- [ ] **`pages.yml`:** runs on pushes to `main` plus `workflow_dispatch`. Concurrency group `pages`.
      Permissions: `contents: read`, `pages: write`, `id-token: write`. Uses `configure-pages`,
      `upload-pages-artifact` and `deploy-pages`, with a `github-pages` environment.
- [ ] **Reports:** the latest unit test report and coverage HTML are published under `/reports/`.
      They are published even when tests fail, so failures are visible; release gating stays in
      #32. Reports are labelled as **mocked unit tests**. In-game results appear only in iteration
      checkpoint pages written from actual runs.
- [ ] **Release links:** the install page links to the latest GitHub Release and the changelog.
      Release notes and versions come only from semantic-release output, never typed by hand.
- [ ] **Content limits:** no secrets, saves, rulebook text, Workshop assets or proprietary images on
      the site.
- [ ] **Owner setup:** the one-time setting (Settings → Pages → Source: GitHub Actions) is
      documented in `docs/developer/ci-and-pages.md`, along with the local preview command.
- [ ] **Evidence:** a successful Pages deploy run and the live URL recorded in the PR or checkpoint.
