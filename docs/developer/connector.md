# MeepleMesh Connector (developer notes)

Issue #37. The MeepleMesh Connector is a small program that runs on the host's
computer, keeps cloud provider API keys **outside Tabletop Simulator (TTS)** and
adds them to inference requests from the mod. Players set it up from the
**"Connect a model" setup guide** in the host panel; the player-facing page is
[Connect a cloud model](../user-guide/connect-cloud-model.md).

**Labels:** **verified** = run with evidence recorded; **mocked** = run against
stand-ins (mock HTTPS upstreams, mocked TTS globals); **untested** = not run.
**Nothing here has been run in TTS, on Windows or on macOS, or against a real
provider.** See [What is verified](#what-is-verified).

| Path | What |
| --- | --- |
| `connector/cmd/meeplemesh-connector/` | `main`: flags, single-instance check, banner, browser launch |
| `connector/internal/connector/` | server, proxy, settings page, key stores, caps, redaction, autostart, tests |
| `connector/scripts/release.sh`, `package.py` | cross-compile, package and checksum release assets |
| `sdk/connector/client.lua` | TTS side: port probing, status/check/models |
| `sdk/ui/connect_flow.lua` | TTS side: the guided setup section of the host panel |

## Technology choice: Go

Requirement: one download per platform that runs with **no language runtime,
installer, terminal or config file**.

- **Go** produces a single static executable per OS/architecture with
  `CGO_ENABLED=0`, cross-compiled from one Linux CI runner (`GOOS`/`GOARCH`).
  The HTTP server, TLS client, HTML templates and JSON are in the standard
  library; `net/http/httptest` gives mock HTTPS upstreams for tests.
- Python + PyInstaller (the fallback) cannot cross-compile (one build machine
  per OS), produces larger, slower-starting bundles and is flagged more often
  by antivirus heuristics. Node single-executable apps have similar issues.
  Rust would work as well but adds a second toolchain the project does not use.
- Toolchain: Go 1.24.1+ (`connector/go.mod`; 1.24.1 because the PDF module asks for it; `GOTOOLCHAIN=local` in the Makefile
  so nothing is downloaded implicitly). CI installs it with `actions/setup-go`.

**Dependencies** (all permissive licences, read from the module sources):

| Module | Version | Licence | Why |
| --- | --- | --- | --- |
| `github.com/zalando/go-keyring` | v0.2.8 | MIT | OS credential store (Windows Credential Manager, macOS Keychain via `/usr/bin/security`, Linux Secret Service) |
| `github.com/danieljoos/wincred` | v1.2.3 | MIT | Windows backend of go-keyring |
| `github.com/godbus/dbus/v5` | v5.2.2 | BSD-2-Clause | Linux Secret Service backend |
| `golang.org/x/sys` | v0.27.0 | BSD-3-Clause | Windows registry (start with computer) |
| `github.com/ledongthuc/pdf` | v0.0.0-20261125152515-e8918f005efa | BSD-3-Clause | Text extraction from PDF rulebooks (#67); standard library only, no further modules |

These licences require the copyright notice and licence text to accompany
redistributed binaries, so every release archive carries a
`THIRD_PARTY_NOTICES.txt`. The table is for reading only: the file is
**generated at build time** (`connector/scripts/notices.py`, called by
`release.sh` for each GOOS/GOARCH) from `go version -m <binary>`, so it lists
exactly the modules linked into that binary (every OS links the PDF module;
Windows links wincred and `x/sys`, Linux links godbus, macOS only go-keyring; test-only modules such as
testify, go-spew, go-difflib, objx and yaml.v3 are not linked) plus the Go
toolchain's own `LICENSE` from `GOROOT`. Licence texts are read from the module
cache. The build fails if a linked module has no licence file or its licence is
not recognised as MIT, BSD-2-Clause, BSD-3-Clause, Apache-2.0 or ISC (matching
is conservative; ambiguous text is refused), so a new or changed dependency is
a conscious decision: read its licence, and extend `classify()` only if it is a
standard permissive one. `.github/scripts/verify-release-zip.py` fails the
release if an archive lacks the file, if a module the binary links is missing
from it or has no licence text, or if the toolchain version differs. The
settings page footer and `--version` point to the file. v1.0.0's assets lack
the notices and are not edited in place; the next release's notes say so.

## How it works

```
TTS (host Lua) --http://127.0.0.1:47326/p/openai/v1/chat/completions--> Connector
   no key                                                          | adds Authorization: Bearer <key>
                                                                   v
                                      https://api.openai.com/v1/chat/completions (fixed per provider)
```

### Port

- **Default port 47326**; when it is busy the Connector tries **47327, 47328,
  47329** in turn (`CandidatePorts` in `listen.go`). TTS probes the same list
  (`sdk/connector/client.lua`), so the host never types a port. `--port N`
  overrides it (then TTS only finds it if N is one of the candidates).
- Chosen because it is outside the Windows dynamic port range (49152-65535)
  and not a well-known development port. It was **not** checked against the
  IANA registry (not reachable from the build environment); Linux's default
  ephemeral range (32768-60999) includes it, which the fallback covers.
- Starting the Connector a second time finds the running one and just opens
  its settings page.

### Endpoints (all on 127.0.0.1)

| Method and path | Used by | Returns |
| --- | --- | --- |
| `GET /meeplemesh/status` | TTS (polling) | `app`, `api` (1), `version`, `default_provider`, `providers[]` (`id`, `label`, `key_configured`, `default_model`, `upstream_host`, `last_problem`), `key_store`, `settings_url`, `usage`, `limits`. **Never a key.** |
| `GET /meeplemesh/check?provider=ID[&fresh=1]` | TTS | `result`: `ok`, `unverified` (provider has no model list), `no_key`, `key_rejected`, `unreachable`, `timeout`, `provider_error`, `unknown_provider`; cached 20 s. The key is tested with the provider's `GET /models`, except OpenRouter, whose model list needs no key: there `GET /key` is asked first (401 means `key_rejected`) |
| `GET /meeplemesh/models?provider=ID` | TTS | sorted model ids from the provider's `GET /models` (max 2000; OpenRouter lists about 460) |
| `GET /meeplemesh/rules/status` | TTS | `loaded`, `name`, `sections`, `bytes`; `loaded: false` and zero values when no rulebook is loaded |
| `GET /meeplemesh/rules/search?q=WORDS[&limit=N]` | TTS | `sections[]` (`id`, `heading`, `text`, `score`), `total_sections`; 404 `no_rulebook`, 400 `bad_query` (empty `q`) |
| `POST /v1/chat/completions` | TTS | forwarded to the default provider |
| `POST /p/ID/v1/chat/completions` | TTS | forwarded to provider ID, only if it is set up |
| `GET /` | browser | settings page |
| `POST /settings/unlock` | settings page | CSRF token and the settings code from the Connector window: sets the presence cookie (SA-3, #71) |
| `POST /settings/save`, `POST /settings/forget` | settings page | CSRF token **and** presence cookie required |
| `GET /settings/diagnostics` | settings page | CSRF token required (no secrets, no settings code) |
| `POST /settings/rules` (multipart form), `POST /settings/rules/forget` | settings page | CSRF token **and** presence cookie required: upload or replace the rulebook, remove it |
| anything else | | 404 JSON |

Chat requests must be `application/json`, at most 2 MiB, one JSON object with a
non-empty `messages` list of objects; `model` is filled from the provider's
default model when missing; `stream: true` is refused (TTS has no streaming,
audit D8). The body is re-encoded; **no header from TTS is forwarded**. The
upstream request carries only `Authorization`, `Accept`, `Content-Type`,
`User-Agent` and the provider's fixed extra headers (OpenRouter: `X-Title`).
Redirects are not followed. Replies over 16 MiB are refused.

Errors are OpenAI-shaped (`{"error":{"message","type":"meeplemesh_connector","code"}}`)
so the mod's provider module shows the message:

| Situation | HTTP | `code` |
| --- | --- | --- |
| no key for the provider | 401 | `no_key` |
| provider not set up / unknown | 404 | `unknown_provider` |
| provider rejected the key (upstream 401/403; its message is replaced, it may quote the key) | 401 | `upstream_auth` |
| provider unreachable | 502 | `upstream_unreachable` |
| provider slower than the timeout | 504 | `upstream_timeout` |
| request or session/day cap reached | 429 | `meeplemesh_cap_reached` |
| malformed request | 400 / 413 / 415 | `malformed_request`, `too_large`, `bad_content_type` |
| other upstream errors | upstream status | upstream body, key redacted |

The rulebook read routes use the same shape: 404 with `no_rulebook` when
nothing is loaded, and 400 with `bad_query` when `q` is empty or missing.

### Providers

Built in: **OpenAI** (`https://api.openai.com/v1`), **OpenRouter**
(`https://openrouter.ai/api/v1`) and **Other OpenAI-compatible service**,
whose address the user types on the settings page (must be `https://`, no user
info, query or fragment). None has been called with a real key (see
[Manual live-provider check](#manual-live-provider-check-optional)).

### Keys

- Stored in the OS credential store under service `MeepleMesh Connector`,
  account = provider id. At start the Connector reads a name that never
  exists; "not found" means the store works.
- **Fallback** (no Secret Service, e.g. a Linux desktop without a keyring, or
  `--key-store=file`): `keys.json` in the data folder, written with mode
  `0600` in a `0700` folder. On Windows the file inherits the user profile's
  permissions (`%AppData%` is private to the user by default; not verified).
  The settings page shows a yellow notice with the file path when the fallback
  is used.
- **Migration (SA-5, #72):** when the OS store answers at start and a
  `keys.json` is left from an earlier fallback, every key is written to the OS
  store and read back; only if all succeed is the file overwritten with zeros
  and deleted (best effort: SSDs and copy-on-write file systems may keep old
  blocks). If any key fails, the keys already written are removed from the OS
  store again, the file is left untouched and the Connector keeps using it,
  with a notice. Mocked in Go tests (`keystore_test.go`); **UNVERIFIED** with
  the real Windows Credential Manager, macOS Keychain and Secret Service
  (checklist C-11).
- Data folder: `os.UserConfigDir()/MeepleMesh Connector` (`%AppData%`,
  `~/Library/Application Support`, `~/.config`), holding `settings.json`
  (non-secret), `usage.json` (daily counters), the rulebook files below when
  one is loaded and, for the fallback only, `keys.json`.
- A key is pasted into a password field on the settings page, trimmed,
  checked (at least 20 and at most 512 characters, no spaces, not an
  example such as `your-api-key`, `<...>`, `xxxxxxxx` or one repeated
  character; SA-10, #74), stored, and never shown again (the page shows
  "Key saved"). It is never logged, never in a response, never in the status.

### Caps and timeout

Optional, 0 = no limit: requests per session (since the Connector started),
requests per day and tokens per day (local calendar day, persisted across
restarts). Tokens come from the provider's `usage.total_tokens`. The
Connector **cannot see money**: a dollar cap would need per-model prices,
so "spend" is approximated by tokens (deviation from the issue's wording,
documented on the settings page). The upstream timeout is 5-600 s (default
120); TTS has its own per-request timeout in the panel.

### Rulebook

The host can give the Connector a text copy of the game's rules (issue #9).
TTS later asks for the few sections that fit an AI decision; see
[Rulebook excerpts (#9)](agents.md#rulebook-excerpts-9) for the prompt side.

- **Accepted:** a UTF-8 `.txt` or `.md` file of at most 2 MiB, or a PDF with
  a text layer (see [PDF rulebooks](#pdf-rulebooks-67)). Invalid UTF-8, NUL
  bytes, empty files and larger files are refused with a fixed notice; other
  formats must be converted to text first. A leading UTF-8 BOM
  and Windows line endings are normalised. The display name is the file name
  without its folder, printable characters only, at most 80 characters
  (`rulebook` when nothing is left).
- **Sections:** a line of one to six `#` followed by a space is a Markdown
  heading and starts a section; text before the first heading is kept as a
  section without one. Without any heading, paragraphs are grouped into
  `Part 1`, `Part 2`, ... sections of about 1500 characters. A section longer
  than 2000 characters is split into parts, and the later parts get
  `(part N)` appended to the heading. At most 2000 sections are kept and a
  file with no text is refused.
- **Search:** the query is cut to 200 characters and split into lowercase
  words of at least 3 letters or digits, with a small fixed stop-word list
  removed. A section scores one for each occurrence of a query word in its
  text and three for each occurrence in its heading; the best matches come
  first (ties by section id). A reply has the top 3 by default (the `limit`
  parameter may ask for fewer or more), at most 5, and at most 6000 bytes of
  excerpt text (the last hit may be cut short with `…`).
- **Storage:** the original text bytes (for a PDF: the extracted text, never
  the PDF) go to `rulebook.txt` and the display name
  to `rulebook-name.txt` in the data folder (next to `settings.json`), written
  atomically with mode `0600`. The original text is kept, so sections are
  parsed again at start-up; a damaged file logs `rulebook could not be loaded`
  and the Connector still starts, without a rulebook. Removing the rulebook
  deletes both files.
- **Logs:** counts only, never the text, file name, path or queries:
  `rulebook saved: <n> sections, <n> bytes` (with ` (from a PDF)` appended for
  PDFs), `rulebook removed`, `rulebook upload refused: bad token`, `rulebook
  upload refused: PDF <notice code>`, `rulebook could not be loaded`. The search
  handler logs nothing.
- **Uploads:** the body is capped at 16 MiB plus 64 KiB (the PDF limit), and
  the multipart form is parsed with the same in-memory limit, so no part of an
  upload is spooled to a temporary file. A text file is still refused above
  2 MiB.
  The data folder always exists when the Connector runs (the user config
  folder unless `--data-dir` says otherwise).

### PDF rulebooks (#67)

**Decision:** the Connector extracts the text of a PDF itself, instead of only
documenting conversion outside MeepleMesh. Go's standard library has no PDF
reader, so this adds one dependency, chosen after a review on 2026-12-07:

| Candidate | Licence (module's `LICENSE`) | Dependencies | Maintenance | Verdict |
| --- | --- | --- | --- | --- |
| `rsc.io/pdf` v0.1.1 | BSD-3-Clause | standard library | frozen since 2014, no `go.mod` | not chosen |
| `github.com/ledongthuc/pdf` | BSD-3-Clause | standard library | maintained fork of `rsc.io/pdf` (latest commit 2026-11-25; malformed-input and encryption tests) | **chosen** |

Both downloaded through the module proxy; `notices.py` classifies the chosen
module as BSD-3-Clause, so the licence allow-list needed no change. The module
requires Go 1.24.1, hence the `go` line in `connector/go.mod`.

How it works (`connector/internal/connector/pdftext.go`):

- An upload is a PDF when its bytes start with `%PDF-` (the file name does
  not matter). Its text is extracted, cleaned (invalid UTF-8 and control
  characters dropped, blank-line runs collapsed, one blank line between
  pages) and then handed to `ParseRulebook`: sectioning, search, storage and
  every later limit are the text path's. Only the extracted text is saved.
- **Limits:** 16 MiB PDF, 300 pages (checked before any page is read), 2 MiB
  of extracted text (checked after every page), 20 s wall clock, one
  extraction at a time.
- **Failure modes**, each a fixed notice code: `e_rules_size` (over 16 MiB),
  `e_pdf_pages`, `e_pdf_text` (over 2 MiB of text), `e_pdf_locked` (any
  encrypted PDF, including ones that open without a password),
  `e_pdf_broken` (the parser failed or panicked), `e_pdf_no_text` (no text
  layer, e.g. a scanned rulebook: there is no OCR), `e_pdf_slow` (timeout),
  `e_pdf_busy` (an earlier extraction is still running).
- **Robustness:** the parser runs in a worker goroutine with `recover()`, so
  a panic on a malformed file becomes `e_pdf_broken` and never stops the
  Connector. A worker that times out cannot be killed; it keeps the single
  extraction slot until it ends, so a parser stuck in a loop makes later PDF
  uploads report `e_pdf_busy` (restart the Connector) instead of piling up
  goroutines. Text uploads are not affected.
- **Not bounded:** memory inside one page. A page's content stream is
  decompressed by the parser, so a crafted "zip bomb" page can use a lot of
  memory before the per-page text check runs (the 20 s timeout still answers
  the request). See the [security audit](security-audit.md#sa-13).
- Parser messages are never logged or shown (they can quote file bytes), and
  the parser's debug output stays off (`pdf.DebugOn` is never set).
- **Tests** build tiny PDFs by hand inside the test (invented text, no files
  committed; `make forbidden` refuses `*.pdf`) and cover extraction, empty and
  scanned pages, truncated and malformed files, bad xref offsets, oversized
  files, too many pages, too much text, user-password and unknown-handler
  encryption, recovered panics, timeout and the busy slot.
- **Nothing outside the Connector changed:** the text/Markdown upload behaves
  as before (its tests are unchanged apart from the page's `accept` list),
  the TTS side (`sdk/connector/rules.lua`) and the rules-search API are
  untouched, and sessions without the Connector (local model) work exactly as
  before. There is still no in-game way to paste rules without the Connector;
  that is outside #67.

### Settings page security

Served only on 127.0.0.1. Every request passes a guard that refuses:

- peers that are not loopback (`RemoteAddr`), even though the listener is
  bound to `127.0.0.1` only;
- a `Host` header other than `127.0.0.1`, `localhost` or `[::1]` with the
  Connector's port (**DNS rebinding**);
- any `Origin` other than the Connector's own, and `Sec-Fetch-Site:
  cross-site|same-site` (other web pages calling the proxy and spending the
  user's quota).

State-changing requests and diagnostics need a **per-launch random token**
(32 bytes) embedded in the page and compared in constant time.

The token only stops other web pages: any program on this computer can read
the page. So **settings changes also need user presence** (SA-3, #71): at
start the Connector prints a six-digit **settings code** in its own window
(`Options.Presence`, the console; never the log ring, diagnostics, status or
any HTTP answer). `POST /settings/unlock` with the right code sets a random
`mm_presence` cookie (HttpOnly, SameSite=Strict, valid until the Connector
stops); save, key delete, rulebook upload and rulebook removal refuse requests
without it (`/?n=locked`). Five wrong codes replace the code with a new one,
printed in the window. A program that can only send HTTP requests cannot
complete this; software that can read the user's screen or console can (see
the threat model). A future build without a console window must show the code
somewhere only the user sees. The page sets
a strict Content-Security-Policy (nonce scripts/styles, `form-action 'self'`,
`frame-ancestors 'none'`), `X-Frame-Options: DENY` and `Cache-Control:
no-store`. Notices are chosen from a fixed table; request text is never
reflected.

### Logging and diagnostics

One line per event to the console window (start, port, key store, each chat
request's provider, model, status, duration and size, refusals, settings
changes); never bodies, headers or keys. Every line goes through a redactor
that removes stored keys and credential-like patterns (`Bearer ...`,
`sk-...`, `api_key=...`). The last 200 lines are kept in memory. **Copy
diagnostics** on the settings page builds a report (version, OS, port, key
store kind, providers with flags, limits, usage, recent log), redacts it
again and copies it to the clipboard.

### Start with my computer

Off by default; a checkbox on the settings page. Windows: `HKCU\...\Run`
value `MeepleMesh Connector`; macOS: `~/Library/LaunchAgents/com.meeplemesh.connector.plist`
(`RunAtLoad`); Linux: `~/.config/autostart/meeplemesh-connector.desktop`.
The login item passes `--background`, which opens the browser only if no key
is set. On Windows the console window still appears at login (known
limitation; a GUI-subsystem build or tray icon is a follow-up).

## Threat model

**Protects:**

- **The key stays out of TTS**: out of saves (`onSave`, script state, UI
  XML), chat, `log()`, notebook and other players' clients (audit section 6,
  L1 to L12). TTS sends requests with no `Authorization` header.
- **Out of logs, errors and status**: redaction everywhere; provider error
  messages for rejected keys are replaced, other upstream bodies have the key
  replaced.
- **Other machines**: loopback bind and peer check; nobody on the LAN or the
  internet can use the proxy.
- **Web pages in the user's browser**: Host/Origin/Sec-Fetch checks and the
  CSRF token stop drive-by use of the proxy, DNS rebinding and settings
  changes.
- **Not an open relay**: the upstream is fixed by the Connector (catalogue or
  the address typed on its own page, HTTPS only, certificates verified, no
  redirects). TTS can choose only among providers the user set up. Without
  this, any script in any loaded mod could send the user's key, or route
  requests through the user's machine, to a destination of its choosing.
  The "Other" provider's saved key is **bound to its address**: changing the
  address deletes the key unless a new one is pasted in the same form, because
  any local client (not only the browser) can read the settings page's token
  ([security audit SA-1](security-audit.md#sa-1)).
- **The rulebook stays on the host's computer**: it is user-provided, possibly
  copyrighted text, never part of the TTS save, and TTS receives only the
  bounded excerpts it asks for over loopback.
- **Rulebook text is untrusted input to the model** (prompt injection): TTS
  frames it as reference text only and strips the block delimiters before it
  enters a prompt (`sdk/security/observation.lua`). The host is trusted to
  choose which file to load.
- **The rulebook routes get the same protection as the rest**: the
  loopback/Host/Origin guard for every request, and the CSRF token for the
  upload and remove forms.

**Does not protect against:**

- **Other software running as the same user, other OS users, and scripts in
  any TTS mod** (if TTS reaches loopback, P04). Any local client can call
  `127.0.0.1:47326` and spend the user's quota, and, because the settings
  page's CSRF token only stops other web pages, change the settings: caps,
  default provider, keys, rulebook, start with computer
  ([security audit SA-3](security-audit.md#sa-3)). Caps limit accidental
  spending, not hostile software. Same-user programs can also read the
  fallback key file or ask the OS credential store (depending on the OS's
  prompts). Malware on the computer is out of scope.
- **A malicious host or mod.** Any TTS script on the host's machine (including
  other mods loaded in the same game) can call the Connector, use the
  configured providers and read model replies. It cannot read the key. The
  host is trusted (docs/ARCHITECTURE.md).
- **The provider itself**, and anyone the provider shares data with.
- **Unsigned binaries** can be swapped by an attacker who controls the
  download path; the SHA-256 checksums on the release page help only if the
  user checks them.

## Packaging and releases

`connector/scripts/release.sh <version>` (called by semantic-release's
`prepareCmd` after `scripts/build-release.sh`, by CI with `0.0.0-ci`, and by
`make release`) builds with `CGO_ENABLED=0 -trimpath -buildvcs=false
-ldflags "-s -w -buildid= -X main.version=<v>"` for:

| Asset | Contents |
| --- | --- |
| `meeplemesh-connector-<v>-windows-x64.zip`, `-windows-arm64.zip` | `meeplemesh-connector.exe`, `THIRD_PARTY_NOTICES.txt` |
| `meeplemesh-connector-<v>-macos-arm64.zip`, `-macos-x64.zip` | `meeplemesh-connector` (mode 0755), `THIRD_PARTY_NOTICES.txt` |
| `meeplemesh-connector-<v>-linux-x64.tar.gz`, `-linux-arm64.tar.gz` | `meeplemesh-connector` (mode 0755), `THIRD_PARTY_NOTICES.txt` |

Windows was a bare `.exe` in v1.0.0. It is a ZIP now so the notices travel with
the program (the alternative, a separate notices asset, can be lost when the
file is copied to another computer).

`package.py` writes archives with fixed timestamps/owners and merges their
SHA-256 lines into `dist/SHA256SUMS.txt`. Two builds on the same machine gave
byte-identical files (checked here); reproducibility across Go patch versions
or machines is not checked. `.github/scripts/verify-release-zip.py` requires
all six assets once any is present, the right version, and a checksum line for
every file. The assets are attached to the same GitHub Release as the mod.
**No code signing.**

### Code signing and notarization (owner decision needed)

Unsigned, Windows SmartScreen shows "Windows protected your PC" and macOS
Gatekeeper refuses to open the file until the user allows it (instructions in
the user guide). Options, prices **unverified, check before deciding**:

| Option | Covers | Approximate cost | Notes |
| --- | --- | --- | --- |
| Apple Developer Program (Developer ID + notarization) | macOS | about US$99/year | Removes the Gatekeeper block once notarized. Needs a macOS runner (or `rcodesign`) and an app-specific password or API key as CI secrets. Shipping a `.app` bundle would also avoid the Terminal window. |
| Microsoft Trusted Signing (Azure) | Windows | about US$10/month | Cheapest Windows route; eligibility rules for individuals apply; SmartScreen reputation still builds over time. |
| OV code-signing certificate from a CA | Windows | roughly US$200-500/year | Since 2023 keys must live on a hardware token or cloud HSM, which complicates CI. |
| EV code-signing certificate | Windows | roughly US$300-700/year | Faster SmartScreen reputation; same HSM requirement. |
| SignPath Foundation | Windows | free for qualifying open-source projects | Application and review process; signing runs in their service. |
| Stay unsigned | both | none | Current state. Documented warnings; checksums published. |

No certificates, keys or signing secrets are in the repository.

## TTS side

- `sdk/connector/client.lua` probes `GET /meeplemesh/status` on 47326-47329,
  validates `app` and `api`, and exposes `check` and `models`. The first port
  (last known, else 47326) gets two 30 s attempts, because TTS holds a request
  to a new address while its network-access prompt is open and asks again for
  every new port (#86). If it only timed out, the probe stops there and reports
  `waiting` (the guide says to click Allow, #87): it never moves on to the
  other ports while a prompt may be open (#105). The other ports (3 s each) are
  tried only after the first port answered without the Connector. The guide's
  automatic re-checks (`quick`) try them only when another program answered on
  the first port, so a stopped Connector costs one address per check, not a
  new prompt per port over time (#105). A new probe abandons the previous one.
- When the Connector cannot bind any candidate port it names each port and the
  reason (in use, or access denied: on Windows possibly a reserved range, see
  `netsh interface ipv4 show excludedportrange protocol=tcp`) and exits (#105).
- While an AI request has run `THINKING_NOTICE_S` (10 s) without an answer, the
  game window's "AI thinking" line names the address to allow in TTS's network
  prompt (`sdk/agents/messages.lua`, #105). Requests use the same WebRequest
  transport as the providers; no key is ever sent.
- `sdk/ui/connect_flow.lua` is a host-panel section (`controller:add_section`).
  The **Setup guide** button (always visible) opens an overlay with three
  choices; *Cloud provider* shows four numbered steps, the release page
  `https://github.com/AndyW98/meeplemesh/releases/latest` in a read-only text
  field, and a status line. While the overlay is open it polls every 3 s until
  connected. States: *searching*, *waiting for TTS's network prompt*, *not running*, *TTS blocked localhost*,
  *incompatible Connector*, *no key*, *checking*, *key rejected*, *provider
  unreachable*, *provider error*, *connected*. When connected it sets the
  connection mode to Connector, the base URL to
  `http://127.0.0.1:<port>/p/<provider>/v1` and the model to the provider's
  default (or a model picked from the Connector's list), and offers **Test
  connection** (the normal #3/#4 test, through the Connector).
- The guide opens by itself the first time the host opens the panel in a save,
  and can be reopened any time. In Connector mode a returning host goes
  straight to *Connected*; on load the mod probes once quietly and follows the
  Connector to a new port.
- **TTS blocking localhost** cannot be told apart from "not running" with
  certainty: the flow treats WebRequest errors containing `insecure`, `not
  allowed`, `cleartext`, `blocked` or `denied` as blocked. This is a heuristic
  until probe P04 records TTS's real error strings.
- **Open download page button:** omitted. The TTS API docs document no way to
  open the system browser; probe P09 (`tools/probes/p09_open_url.lua`) checks
  the alternatives (clickable chat links, copying from a read-only field,
  Tablet browser).
- Saved with the game (Global `onSave`): `connector = { seen, port,
  provider }` only.

**Gate (issue #37 dependencies):** the whole TTS side depends on TTS allowing
plain-HTTP requests to `127.0.0.1` (audit D9, probe P04, not yet run). If P04
shows it is blocked, the documented next step is to evaluate loopback HTTPS
with a locally trusted certificate before continuing; that is not built.

## What is verified

| Item | Status | Evidence |
| --- | --- | --- |
| Header injection, TTS headers dropped, fixed upstream, provider path routing | mocked | `go test`, `proxy_test.go` (httptest TLS upstream) |
| Key never in logs, error replies, success replies, status, diagnostics, settings page | mocked | `proxy_test.go`, `server_test.go` |
| Loopback-only listener, port fallback, non-loopback peers refused | mocked (real sockets on this Linux container) | `TestListenLoopbackOnlyWithFallback`, `TestGuardRefusesNonLoopbackPeers`, `TestFindRunningAndRealServer` |
| TTS-chosen upstreams refused (unknown provider, other paths, absolute-form target, Host header, body fields), HTTPS only, certificate verified, redirects not followed | mocked | `TestRefusesTTSChosenUpstreams`, `TestCustomProviderMustBeHTTPS`, `TestUpstreamCertificateIsVerified`, `TestRedirectsAreNotFollowed` |
| Timeouts, unreachable upstream, caps (session/day/tokens, midnight reset, persistence) | mocked | `TestTimeout`, `TestUnreachableUpstream`, caps tests |
| Malformed requests | mocked | `TestMalformedRequests` |
| Rulebook upload, limits, sectioning, keyword search, `0600` storage, start-up reload | mocked | `rules_test.go`, `server_test.go` (`TestRules...`) |
| Rulebook routes guarded; CSRF token; text, file name, path and query never logged | mocked | `TestRulesUploadRefusals`, `TestRulesRoutesAreGuarded`, `TestRulesForgetNeedsToken` |
| Rulebook lookups from TTS (`sdk/connector/rules.lua`) | **untested in TTS** | plain HTTP to `127.0.0.1` (probe P04) is not yet run |
| CSRF token, Origin/Host checks, form validation, no reflection | mocked | settings page tests |
| File key store 0600, autostart files (XDG, launchd plist) | run on Linux | `TestFileKeyStoreIsUserOnly`, `TestAutostartFiles` |
| Windows registry autostart, macOS/Windows credential stores | **untested** (compiles for both: `GOOS=windows/darwin go vet`) | |
| Linux binary starts, falls back to the file store without Secret Service, serves status, refuses a foreign Host, refuses chat without a key, detects a second instance | run locally (container, no browser) | manual smoke run during #37 |
| Cross-compiled binaries for 6 targets, checksums, inspector | run locally | `connector/scripts/release.sh 0.0.0-ci` + `verify-release-zip.py`; `test_package.py` |
| Lua client and setup flow states (not running, no key, rejected key, unreachable, TTS blocked, incompatible, fallback port, returning user, test through Connector) | mocked (WebRequest/Wait stubs) | `tests/spec/connector/client_spec.lua`, `tests/spec/ui/connect_flow_spec.lua`, `connect_flow_wiring_spec.lua` |
| Anything in TTS, on Windows/macOS, with a real provider, browser opening, OS keychains | **untested** | checklist below |

## Manual checklist (not yet run)

Status: **not yet run.** Needs the owner's machines. Use a local development
save; never record keys.

| # | Check | Expected | Result |
| --- | --- | --- | --- |
| C-1 | Windows: download the `.zip` from a release, extract it, double-click `meeplemesh-connector.exe` | SmartScreen warning as documented; after "Run anyway" a console window and the settings page in the default browser | not yet run |
| C-2 | macOS (Apple silicon and Intel): unzip, open | Gatekeeper block as documented; after allowing, Terminal window and settings page | not yet run |
| C-3 | Linux: extract, run from a file manager and from a terminal | settings page opens (`xdg-open`); OS store used on a desktop with a keyring | not yet run |
| C-4 | Save a key for each OS; check Credential Manager / Keychain Access / Seahorse | entry `MeepleMesh Connector` / provider id; no `keys.json` | not yet run |
| C-5 | Start a second copy | it opens the running one's page and exits | not yet run |
| C-6 | Occupy 47326 (e.g. `python3 -m http.server 47326 --bind 127.0.0.1`), start the Connector | uses 47327; TTS still finds it | not yet run |
| C-7 | From another computer on the LAN, open `http://<host-ip>:47326/` | connection refused | not yet run |
| C-8 | "Start the Connector when I log in" on, log out and in; then off | starts at login without opening the browser (key set); entry removed when off | not yet run |
| C-9 | Copy diagnostics | report in clipboard, no key, no full paths of personal folders beyond the data folder | not yet run |
| C-11 | Run once with `--key-store=file`, save a key, then start normally on a system with a working OS store | page notice "Moved 1 key(s) ..."; key in the OS store; `keys.json` gone (SA-5, #72) | not yet run |
| C-12 | Open the settings page, try **Save** before unlocking, then unlock with the window's code | "Settings are locked", then saves work; the code is not in **Copy diagnostics** (SA-3, #71) | not yet run (checked on Linux with curl against a real binary only) |
| C-10 | Rulebook: upload a `.md` file, reload the page, then remove it | "Loaded: <file name> — <n> sections."; the rulebook section stays on the Connector; "Rulebook removed." and "No rulebook loaded." after removal | not yet run |
| T-1 | TTS: open the panel in a new save | setup guide opens with three choices | not yet run |
| T-2 | Cloud provider, Connector not running | "not running" and steps; download address can be copied (P09 URL-3) | not yet run |
| T-3 | Start the Connector without a key | flow switches to "no key" within ~3 s and shows the Connector page address | not yet run |
| T-4 | Save a wrong key, then a right one | "rejected", then "Connected" without clicking anything | not yet run |
| T-5 | Disconnect the internet with the Connector running | "cannot reach" | not yet run |
| T-6 | Test connection, then play one AI decision | test passes through the Connector; one decision completes | not yet run (needs #5) |
| T-7 | Save, reload; reopen the guide | goes straight to "Connected" | not yet run |
| T-8 | Search the save file for the key and for `Bearer` (`tools/probes/scan_save.py` style) | not found | not yet run |
| T-9 | If P04 shows TTS blocks `http://127.0.0.1` | flow shows "TTS blocked"; record the real error text for the heuristic | not yet run |
| T-10 | With a rulebook loaded and a game adapter wired in, let an AI seat look up a rule | the request reaches `/meeplemesh/rules/search` over loopback and the excerpt appears in the prompt; depends on P04 | not yet run |

## Manual live-provider check (optional)

Not part of CI. With your own key and a small cap (for example 5 requests per
session): start the Connector, save the key, then

```sh
curl -s http://127.0.0.1:47326/meeplemesh/check?provider=openai
curl -s -X POST http://127.0.0.1:47326/p/openai/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{"model":"<model>","messages":[{"role":"user","content":"Reply OK"}]}'
```

Record date, Connector version, OS, provider, model, HTTP status and latency
here. Never record the key or full responses.

| Date | Version | OS | Provider | Model | Result |
| --- | --- | --- | --- | --- | --- |
| — | — | — | — | — | **not yet run** |

## Deferred / follow-up

- In-game verification (T-1 to T-9) and real-OS checks (C-1 to C-9): owner.
- Loopback HTTPS with a locally trusted certificate, if P04 blocks plain HTTP.
- An "Open download page" button, if P09 finds a supported way.
- Screenshots in the user guide for SmartScreen/Gatekeeper (text steps only
  for now; screenshots need the real dialogs).
- Code signing/notarization (owner decision above); a macOS `.app` bundle and
  a Windows build without a console window (tray icon).
- Dollar spend caps (needs per-model prices).
