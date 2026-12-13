# Security audit: API keys and credential isolation (#65)

Audit of how MeepleMesh and the optional MeepleMesh Connector accept, hold,
send, store and dispose of provider API keys. Done on branch
`work/4-65-key-audit` (iteration 4), 2026-12-07, by reading the code and
running the unit tests. It is a defence-in-depth review, not a penetration
test.

**Labels used below.**

- **verified (mocked)**: shown by an automated test against stand-ins (mocked
  TTS globals, `httptest` HTTPS upstreams, in-memory key store). Not run in
  TTS, on Windows or macOS, or against a real provider.
- **code reading**: found by reading the code; no test.
- **assumption**: depends on Tabletop Simulator (TTS) or OS behaviour that is
  documented only or not documented at all. Needs an in-game or platform check.

All tests use **dummy keys** built at run time (for example
`"sk-" .. "proj-" .. "DUMMY..."`), so the repository secret scan never sees a
key shape. No real key was used.

## Summary

| ID | Severity | Finding | Status |
| --- | --- | --- | --- |
| [SA-1](#sa-1) | **high** | Any local client could re-point the Connector's custom provider and receive its saved key | **fixed** (verified, mocked) |
| [SA-2](#sa-2) | medium | Other scripts in the game could call the panel's UI handlers with a forged host player | **partly fixed**; residual risk |
| [SA-3](#sa-3) | medium | Any loopback client can use the Connector and change its settings (caps, keys, rulebook, start at login) | **settings fixed** (settings code, #71); using the proxy stays a residual risk |
| [SA-4](#sa-4) | medium (when enabled) | In-TTS key entry: unmasked field, unverified sync/save, editor port 39999 | open; feature stays **off** |
| [SA-5](#sa-5) | medium | Fallback `keys.json` is left behind in plain text when the OS store is used later | **fixed** (migration, #72; mocked, real OS stores unverified) |
| [SA-6](#sa-6) | medium (when enabled) | In-TTS key sent over plain http to another machine | **fixed** (verified, mocked) |
| [SA-7](#sa-7) | medium (when enabled) | TTS follows redirects; whether the `Authorization` header follows is unknown | open: probe written (#73), **not yet run** |
| [SA-8](#sa-8) | low | Key-at-rest protection on Windows and in OS stores depends on the platform | open: platform check |
| [SA-9](#sa-9) | low | Secret scanning gaps (bearer tokens, `keys.json`, release archive contents, history) | **fixed** (archive and history scans, #75) |
| [SA-10](#sa-10) | low | Short keys are not redacted by the Connector's redactor | **fixed** (short and example keys refused, #74) |
| [SA-11](#sa-11) | info | Prompt injection could steer the AI; generic-mode model text (ask questions, announcements) is filtered before chat | addressed in #16 (mocked tests) |
| [SA-12](#sa-12) | info | Keys stay in Connector memory until it exits | accepted |
| [SA-13](#sa-13) | low | PDF rulebooks are parsed by third-party code (#67): malformed or hostile files | bounded and recovered (mocked tests); memory inside one page not bounded |

No critical finding. The one high finding is fixed on this branch.

## Credential data flow

Where a key can be at each stage. `[K]` marks a place that holds the key;
`=` lines are trust boundaries.

```text
 Provider website (user creates / revokes the key)
        |  user copies the key (clipboard: OS, out of scope)
        v
=================== host computer, user account ========================
 Browser tab: Connector settings page  http://127.0.0.1:4732x/
        |  POST /settings/save (password field, CSRF token, same origin)
        v
 MeepleMesh Connector (Go process)                           [K] memory
   key store:  OS credential store                           [K] at rest
               or fallback keys.json (0600 / Windows ACL)    [K] at rest
   settings.json, usage.json, rulebook.txt:                  no key
   log ring + console, diagnostics:                          redacted
        |  HTTPS, certificate verified, no redirects,
        |  Authorization: Bearer [K], fixed upstream per provider
        v
=================== internet ===========================================
 Provider API (OpenAI / OpenRouter / the "Other" address)    [K]

=================== host computer, TTS process =========================
 MeepleMesh Global script (host Lua)
   Connector mode:  http://127.0.0.1:4732x/p/<id>/v1         no key
   local mode:      local model server                       no key
   custom mode, in-TTS entry ON (off by default, gated on P07):
     host-only InputField -> onEndEdit -> Lua local          [K] memory
     -> Authorization header, https or loopback only         [K] in flight
   onSave / rewind / script_state:  key never written; every string
     scanned for the key and key shapes before saving (persist.lua)
   chat, log(), UI values, notebook, prompts:                no key
=================== other players' TTS clients =========================
 See host-only UI (visibility="Host"); never receive the key.
```

### Trust boundaries

| Boundary | Trusted side | What crosses it | Enforced by |
| --- | --- | --- | --- |
| Provider website / user | the user | the key, once, by copy and paste | the user |
| Browser page -> Connector | the Connector's own page | key, settings | loopback bind, peer check, Host/Origin/`Sec-Fetch-Site` guard, CSRF token (stops **web pages only**, see SA-3) |
| Connector -> provider | the provider | key in `Authorization` | HTTPS, verified certificates, fixed upstreams, no redirects, key bound to the custom address (SA-1) |
| TTS -> Connector | the Connector | prompts, model replies; never the key | Connector adds the key itself; ignores every header from TTS |
| Host Lua <-> other scripts in the same game | **none**: TTS has no isolation between scripts | anything in Global's globals | partial: forged-player check (SA-2) |
| Host <-> other players | the host | UI XML, chat, notebook, save | `visibility="Host"`, `print` (host only), no key in any of them |
| Host computer <-> LAN / internet | the host computer | nothing | loopback-only listener and peer check |
| Same OS user, other programs | **none** | everything the user can read | out of scope (malware), see residual risks |

### Threat actors

| Actor | Can do today | Cannot do |
| --- | --- | --- |
| Other players in a multiplayer game | see public chat, the table, their own hidden zones | see the host panel, the key, the Connector |
| A promoted player | see `Admin`-visible UI (MeepleMesh uses none) | run scripts (KB: player roles) |
| A script in another mod or object in the same game | call Global functions; read hands and hidden zones through the API; call the Connector (if TTS reaches loopback, P04) and spend quota; change Connector settings (SA-3) | read the key from the Connector (SA-1 fixed); move a built-in provider's key; pass the panel's host check with a forged table (SA-2) |
| A script in any Workshop mod loaded later | same as above for the Connector | as above |
| A web page in the user's browser | nothing useful | read the settings page or token (same-origin policy), call the proxy (Origin / `Sec-Fetch-Site`), rebind DNS (Host check) |
| Another program of the same user | everything the user can do: read `keys.json`, query the OS store (OS prompts vary), use the Connector, run Lua in TTS through port 39999 | (out of scope) |
| Another OS user on the same computer | use the Connector over loopback (SA-3) | read the key (fixed upstreams, SA-1 fixed); read the user's files (OS permissions) |
| A computer on the LAN | nothing | connect (listener on 127.0.0.1, peer check) |
| The provider | see prompts and the key | (out of scope) |
| Prompt injection (rulebook, object names, mod text) | steer the model's chosen action | make MeepleMesh post model text to chat (no such path, SA-11) |

## Findings

### SA-1

**Any local client could re-point the Connector's custom provider and
receive its saved key. Severity: high. Status: fixed, verified (mocked).**

- **What.** The settings page embeds its CSRF token (`page.go`
  `handlePage`), and `checkCSRF` (`server.go:270`) accepts it from any
  client. The token stops other web pages, because the browser's same-origin
  policy keeps them from reading the page. A non-browser client sends no
  `Origin` header (`server.go:215` guard lets that through, as it must for
  TTS), reads the page and its token, then posts `/settings/save` with
  `provider=custom` and its own `https://` address. The saved custom key was
  kept, so the next `/p/custom/v1/chat/completions` request sent
  `Authorization: Bearer <key>` to the attacker's server.
- **Who.** Any program on the computer, any other OS user on it (loopback is
  shared), and, if TTS can reach `127.0.0.1` (probe P04), a script in **any**
  Workshop mod the user loads, through `WebRequest`. This contradicted the
  Connector's documented promise that a mod cannot send the key to a
  destination of its choosing. Built-in providers (OpenAI, OpenRouter) were
  not affected: their addresses are fixed in `settings.go` `Catalog`.
- **Evidence.** Reproduced before the fix with a throwaway test (the mock
  "attacker" server received the dummy key). Regression tests in
  `connector/internal/connector/credential_test.go`:
  `TestNonBrowserClientCannotRepointStoredCustomKey`,
  `TestCustomAddressChangeWithNewKeyKeepsNewKey`,
  `TestCustomSameAddressKeepsKey`, `TestBuiltInProviderAddressIsNotSettable`.
- **Fix.** A saved key is bound to the address it was saved for:
  `handleSave` (`page.go:237-250` and the block after `notice := "saved"`)
  deletes the custom key when the address changes and no new key is pasted
  in the same form, including a change from an empty address (a key left over
  from lost settings must not follow a new address). The page says why
  (`key_cleared` notice) and the provider help text warns in advance.
  Mutation check: disabling the delete makes
  `TestNonBrowserClientCannotRepointStoredCustomKey` fail.
- **Residual.** The same client can still delete the key or replace it with
  its own (SA-3), which is denial of service, not disclosure.

### SA-2

**Other scripts could call the panel's UI handlers with a forged host
player. Severity: medium. Status: partly fixed, verified (mocked); TTS
behaviour is an assumption.**

- **What.** `mmUiClick`, `mmUiEndEdit` and `mmUiKeyEndEdit`
  (`mod/global.lua`, end of file) are Lua globals, because TTS XML calls them
  by name. The host check was `player.host == true` on the argument. Another
  script in the same game could call them with `{ host = true }` and switch
  the connection mode, set a base URL (all AI prompts, with that seat's
  private information, would then go there), start tests and change seats.
  How a foreign script reaches a Global function is **unverified**:
  `Global.call(name, table)` passes one table (so `id` is nil and nothing
  matches); `Global.getVar(name)` returning a callable function is not
  documented.
- **Fix.** `is_host` (`sdk/ui/host_panel.lua:129`) now compares the argument
  with the real host found by `current_host` (`mod/global.lua:102`, from
  `Player.getPlayers()` / `Player.getSpectators()`): it must be a userdata
  when the real host is one (player instances are userdata in TTS, audit
  LUA-12), have the same colour and, when known, the same `steam_id`. If no
  host is found, the old flag check applies, so an unverified API detail
  cannot lock the host out. Tests: `tests/spec/ui/host_panel_spec.lua`
  "forged players (audit SA-2)", `tests/spec/security/credential_leak_spec.lua`
  "ignores forged players". Mutations (dropping the userdata check, dropping
  the colour check) each fail a test.
- **Residual (cannot be fixed in Lua).** A script can pass the real host's
  own `Player` instance (`Player.White` is readable by every script). TTS has
  no isolation between scripts: such a script can also read every hand and
  hidden zone and call `WebRequest` itself. With in-TTS key entry off (the
  default) no key is in TTS to steal. **Owner probe:** whether the host always
  appears in `getPlayers()` or `getSpectators()` (if not, the fallback keeps
  the panel working, without the extra check).

### SA-3

**Any loopback client can use the Connector and change its settings.
Severity: medium. Status: settings changes fixed in #71 (Go tests, and a
local run of the real binary with curl); using the proxy remains a residual
risk.**

**Update (#71).** Settings changes (save, key delete, rulebook upload and
removal) now also need a presence cookie that only a browser unlocked with
the six-digit settings code gets; the code is printed only in the
Connector's window, never in the log ring, diagnostics or any HTTP answer, and
five wrong codes replace it. Tests: `presence_test.go`
(`TestNonBrowserClientCannotChangeSettingsWithoutCode`,
`TestUnlockWithCodeFromWindow`). What remains: any loopback client can still
send chat requests and spend quota up to the caps, and software that can read
the user's screen or console can read the code. The original analysis
follows.

- **What.** Besides chat requests (documented before this audit), the
  readable CSRF token (SA-1) lets any local client, other OS users and,
  subject to P04, any TTS mod script: raise or remove the caps, change the
  default provider and model, delete keys, paste its own key, switch "start
  with my computer", and **replace the rulebook**, which goes into AI prompts
  as reference text (prompt-injection vector, SA-11). The caps are therefore
  a safety net against runaway games, not a security control against hostile
  local software.
- **Why not fixed here.** Every in-band check (a header, a cookie, a second
  token) can be copied by a non-browser client. A real fix needs a step only
  the person at the computer can take, for example a pairing code shown in
  the Connector's console window that the setup guide asks for once, or a
  confirmation in a native window. Both change the "no terminal, no typing"
  setup for non-technical users (#37), so this is an owner decision.
- **Mitigations now.** Loopback only; built-in upstreams fixed; custom key
  bound to its address (SA-1); provider-side spending limits (user guide).

### SA-4

**In-TTS key entry. Severity: medium if enabled; none while off. Status:
open, assumption.**

`ALLOW_IN_TTS_KEY_ENTRY = false` (`mod/global.lua`); the test "ships with
in-TTS key entry OFF" in `tests/spec/ui/global_ui_spec.lua` guards it. If it
is ever switched on: the `InputField` has no masking (audit UI-5); whether
typed text or hidden UI reaches saves or other clients is unverified (L8,
L9, probe P07); and any local process can run Lua in the loaded game through
the external editor port 39999 (EE-8, EE-10) and read the key from Lua
memory. The handling itself is tested: field cleared first, `onEndEdit`
only, memory only, dropped on load and rewind, never saved, redacted
(`host_panel_spec.lua` "API key", `credential_leak_spec.lua`). **Keep it off
until P07 passes; even then the Connector is the recommended path.**

### SA-5

**Fallback `keys.json` is left behind. Severity: medium. Status: open, code
reading.**

`OpenKeyStore` (`keystore.go:191`) picks one store at start: the OS store if
it answers, else `keys.json`. There is no migration: a user who ran once
without a keyring (or with `--key-store=file`) and later gets one keeps the
plain-text `keys.json` forever, and **Delete key** on the page only deletes
from the active store. The page shows the file only when the file store is
active. Follow-up: at start in OS mode, move keys from `keys.json` into the
OS store and delete the file (or at least show a notice with its path).

**Update (#72): fixed.** `MigrateFileKeys` runs at start when the OS store
answers: all keys are written and read back, then the file is overwritten
and deleted; on any failure the copies are removed from the OS store, the
file is kept and stays in use, with a notice. Tests: `keystore_test.go`
(mocked store; the real Windows, macOS and Linux stores are **unverified**,
connector.md C-11).

### SA-6

**In-TTS key over plain http to another machine. Severity: medium if key
entry is enabled. Status: fixed, verified (mocked).**

Custom mode allowed `http://` to non-loopback hosts with only a warning, so
the key would travel in clear text. `request_config`
(`sdk/ui/host_panel.lua:234`) now adds the key only when
`host_config.key_allowed` (`sdk/ui/host_config.lua:274`) says the URL is
`https` or loopback; the warning says the key is never sent. Test:
`host_panel_spec.lua` "sends the key only over https or to this computer".
Mutation (`key_allowed` always true) fails it.

### SA-7

**Redirects in TTS. Severity: medium if key entry is enabled. Status: open,
assumption.**

TTS `WebRequest` follows redirects (audit WR-20). Whether a custom
`Authorization` header is re-sent to a different host after a redirect is not
documented (Unity's behaviour is not verified here). Only custom mode with an
in-TTS key is affected; the Connector refuses redirects
(`server.go:138`, `TestRedirectsAreNotFollowed`). Follow-up: add a redirect
case to probe P04/P07 before key entry is enabled.

**Update (#73): probe written, not yet run.** `probe_server.py` has
`/redirect/<code>/<same|other>` (301, 302, 303, 307, 308; `other` moves from
`127.0.0.1` to `localhost`, a different host for TTS), and P04 sends a POST with
the dummy `Authorization` header to each. Its `/inspect` answer after the
redirect records whether the header was re-sent. The result goes into
`tts-api-audit.md` (WR-20) when the owner runs P04 in TTS. Until then the
assumption stays: in-TTS key entry stays off.

### SA-8

**Key at rest depends on the platform. Severity: low. Status: open, platform
check.**

- `writeFilePrivate` (`keystore.go:174`) writes `0600` in a `0700` folder.
  On **Windows** these modes only set the read-only bit; the file inherits
  the folder's ACL. In `%AppData%` that is private to the user by default
  (unverified); with `--data-dir` pointing elsewhere it is whatever that
  folder allows.
- **macOS:** go-keyring stores items through `/usr/bin/security`; whether
  other programs can then read the item without a prompt depends on the
  item's access list (unverified).
- **Linux:** any program in the user's session can read an unlocked Secret
  Service collection (by design of the platform).
- Manual checks: connector.md C-4 plus "inspect `keys.json`'s ACL on Windows
  (`icacls`)".

### SA-9

**Secret scanning. Severity: low. Status: partly fixed.**

- **Existed:** `scripts/check-forbidden-files.sh` (run by `make check`, which
  CI runs on pull requests, on pushes to `main` and `iteration/**`, and
  before every release) fails on key-shaped
  content (`sk-`, `AKIA`, GitHub tokens, Slack, Google, private keys) and on
  saves, `.env`, key files and caches; `.github/scripts/verify-release-zip.py`
  refuses archive entries whose **names** look like saves, keys or
  credentials.
- **Added:** long bearer tokens (`Bearer` + 32 or more token characters),
  `hf_` tokens and the Connector's `keys.json` file name, with tests in
  `tests/tools/test_repo_hygiene.py` (mutation: removing the bearer pattern
  fails them).
- **One-off history scan:** `git log --all -p` over the fetched refs,
  searched with the same patterns: the only matches are the pattern
  definitions themselves. Clean.
- **Gaps (follow-up):** the scan covers the git index only, not history (no
  CI history scan); release archives are checked by name, not content
  (archives are built from scanned sources, so the risk is low).
- **Update (#75): fixed.** `scripts/scan_secrets.py` uses the same
  `secret_re` (read from `check-forbidden-files.sh`) to scan every commit
  reachable from HEAD (`history`) and every built file and archive member
  (`archives dist`, Connector binaries included). CI runs both on every pull
  request and push (full-history checkout), the release job scans history
  before publishing and the archives in `prepareCmd`. Findings name the commit
  and file only, never the matched text. Tests: `tests/tools/test_scan_secrets.py`.

### SA-10

**Short keys are not redacted. Severity: low. Status: open, code reading.**

The Connector's `Redactor.Add` (`redact.go`) ignores values shorter than 8
characters and the Lua `errors.redact` ignores values shorter than 4, while
`ValidateKey` accepts any non-empty key. Real provider keys are much longer
and keys are never logged in the first place; patterns still catch
`Bearer ...` and `sk-...`. Follow-up: refuse keys shorter than, say, 16
characters on the settings page.

**Update (#74): fixed.** `ValidateKey` refuses keys shorter than 20
characters and example keys (`your-api-key`, `<...>`, `xxxxxxxx`, one
repeated character and similar), with a clear page message. Tests:
`TestValidateKeyRefusesShortAndPlaceholderKeys`, `TestSettingsFormValidation`.

### SA-11

**Prompt injection and public chat. Severity: info. Status: addressed in #16
(mocked tests only).**

Rulebook text, object names, notebook text or other mod content can carry
instructions to the model. Today the model cannot reach chat: model output
is validated as data against the action schema (`sdk/providers/openai.lua`),
seat lines go only to the seat's colour or the host (`sdk/agents/log.lua`,
D14), and nothing calls `printToAll` / `broadcastToAll` with model text
(searched `sdk/`, `mod/`, `adapters/`). An AI's moves are public and could in
principle encode what it knows; that channel is inherent to playing.
**Requirement for any table-talk or chat feature (#15/#16):** treat model
text as untrusted, filter it against every seat's private strings (including
its own hidden information) before anything is shown to other players, and
never let it go to public chat unreviewed.

**#16 (generic actions):** `sdk/sandbox/announce.lua` builds announcements from
public facts only, and `announce.filter` checks any model-provided text (the
*ask* action's question) against every seat-private string on the table
(names, descriptions and tags of non-public objects, including the AI's own
hand, plus container entry names). Matches are redacted, and text that still
contains a private string once spaces and punctuation are removed is
withheld. Chat formatting codes are stripped. Tests:
`tests/spec/sandbox/announce_spec.lua`, `generic_actions_spec.lua`. Residual
risk: a model can still paraphrase or encode what it knows; moves themselves
are public.

### SA-12

**Keys in Connector memory. Severity: info. Status: accepted.**

Go strings cannot be wiped; the key is read from the store per request and
the redactor keeps every key it has seen until the Connector exits, on
purpose, so an old key is still redacted after rotation (`page.go`
`handleForget`). A memory dump needs the same user's privileges (out of
scope).

### SA-13

**PDF rulebook parsing. Severity: low. Status: bounded and recovered (#67,
mocked tests); one residual risk.**

Since #67 the Connector parses PDF rulebooks with `github.com/ledongthuc/pdf`
(BSD-3-Clause, standard library only). A PDF is untrusted input (rulebooks are
downloaded from the internet) and the parser is third-party code that panics
on malformed input. Its text also becomes prompt context, like a text
rulebook (SA-11): a PDF can hide instructions in invisible text, so the
model-side controls of SA-11 apply unchanged.

Controls (`connector/internal/connector/pdftext.go`, `page.go`):

- Only the host can upload (settings page: loopback, Host/Origin checks,
  CSRF token); TTS cannot send a PDF.
- Bounds: 16 MiB upload (request body capped, form kept in memory so nothing
  is spooled to a temp file), 300 pages before any page is read, 2 MiB of
  extracted text after every page, 20 s wall clock, one extraction at a time.
- Panics are recovered in the worker goroutine and become a fixed
  `e_pdf_broken` notice; the Connector keeps running.
- Encrypted PDFs are refused, including those without a user password, so
  MeepleMesh never reads a document its author restricted.
- Nothing from the PDF is logged or shown: no text, no file name, no parser
  error text (it can quote file bytes); the log line carries a fixed notice
  code. The PDF bytes are never written to disk; only the extracted text is
  saved, under the existing rulebook storage rules.

Tests: `TestExtractPDFTextErrors` (truncated, garbage, bad xref, oversized,
too many pages, too much text, encrypted, unknown encryption handler, bad
operators), `TestExtractPDFTextRecoversPanics`,
`TestExtractPDFTextTimeoutAndBusy`, `TestRulesUploadRefusals`,
`TestRulesUploadPDF` (no text or name in the log; only text stored).

**Residual risk:** memory used while decompressing one page's content stream
is not bounded by the Connector (the parser does not expose a hook); a
crafted "zip bomb" page could use a lot of memory before the per-page text
check runs. The timeout still answers the request. A worker that times out
cannot be stopped; it holds the single slot, so later PDF uploads report
`e_pdf_busy` until the Connector restarts. The host chooses the file
themselves, which limits exposure. Follow-up if needed: run extraction in a
child process with an OS memory limit.

## Controls verified by tests

| Control | Evidence |
| --- | --- |
| Key only in `Authorization`, only to the configured upstream host; never in URL, body, other headers or the reply to TTS | `TestKeyOnlyInAuthorizationHeaderToConfiguredHost`, `TestChatForwardsWithInjectedKey` |
| Status, check, models, rulebook status, error replies, log and diagnostics never carry the key, even when the provider echoes it | `TestTTSReadableRoutesNeverCarryKey`, `TestKeyRedactedFromUpstreamErrorsAndBodies`, `TestStatusHasFlagsButNoSecrets`, `TestDiagnosticsNeedTokenAndAreRedacted` |
| Loopback only, Host / Origin / `Sec-Fetch-Site` checks, CSRF for web pages | `TestGuardRefusesNonLoopbackPeers`, `TestGuardRefusesForeignHostAndOrigin`, `TestSettingsPageSavesKeyWithCSRFToken` |
| HTTPS only, certificate verified, redirects refused, TTS cannot choose the upstream | `TestCustomProviderMustBeHTTPS`, `TestUpstreamCertificateIsVerified`, `TestRedirectsAreNotFollowed`, `TestRefusesTTSChosenUpstreams` |
| `settings.json` never holds a key; fallback file `0600` (Linux) | `TestSettingsFileNeverHoldsKeys`, `TestFileKeyStoreIsUserOnly` |
| TTS side, whole Global script with a dummy key: key only as `Authorization` to the base URL; not in saves, chat, `log()`, UI calls, prompts, URLs, other headers or echoed errors; gone after reload; never sent in Connector mode | `tests/spec/security/credential_leak_spec.lua` (mutations: key added in Connector mode, key in the request body, and both redaction layers removed each fail it; removing one layer alone does not, which shows the layers overlap) |
| Save scan drops sections holding the key or a key shape | `tests/spec/state/persist_spec.lua`, `tests/spec/ui/global_ui_spec.lua` "never saves a typed key" |
| Host-only panel, key field `onEndEdit` only | `tests/spec/ui/global_xml_spec.lua` |
| PDF rulebooks: bounded size, pages, text and time; parser panics recovered; encrypted refused; no text, name or parser message logged; only extracted text stored | `TestExtractPDFTextErrors`, `TestExtractPDFTextRecoversPanics`, `TestExtractPDFTextTimeoutAndBusy`, `TestRulesUploadRefusals`, `TestRulesUploadPDF` |

## Residual risks

1. **Other software running as the same user** can read `keys.json`, may
   read the OS store, can use the Connector and can run Lua in TTS through
   port 39999. MeepleMesh cannot defend against malware.
2. **Scripts in the same game, and any Workshop mod's scripts, are not
   isolated** from MeepleMesh by TTS. They can read hidden information through
   the API and use the Connector's providers (subject to P04). Since #71 they
   cannot change its settings without the code from the Connector's window
   (SA-3). They cannot read the key from the Connector.
3. **Other OS users on the same computer** can use the Connector over
   loopback (SA-3).
4. **The provider** sees the key and all prompts.
5. **Caps are not a security boundary** (SA-3): set a spending limit on the
   provider's website.
6. **Unsigned Connector binaries** (connector.md, "Code signing").
7. **PDF parsing memory** inside one page is not bounded (SA-13).

## Rotation and revocation (user steps)

Also in the user guide, [Connect a cloud model](../user-guide/connect-cloud-model.md#change-or-revoke-your-key).

- **Rotate:** create a new key on the provider's website, paste it on the
  Connector page, Save, then delete the old key on the provider's website.
- **Stop using a key on this computer:** Connector page, **Delete key**.
- **Suspected leak:** delete (revoke) the key on the provider's website
  first; that is the only step that stops a copy elsewhere from working.
  Then create a new one.
- **Custom address change:** the saved key is deleted; paste it again.
- **Fallback file:** if the page ever showed "Where keys are kept: ... file",
  check the data folder for `keys.json` and delete it once the key is in the
  system store (SA-5).
- **In-TTS entry** (if ever enabled): the key is memory only; reloading the
  save drops it.

## Manual checks still needed

| Check | For | Where |
| --- | --- | --- |
| TTS can (or cannot) reach `http://127.0.0.1` | SA-1/SA-3 TTS-mod variant, whole Connector path | probe P04 |
| Typed `InputField` text stays out of saves and other clients | SA-4 | probe P07 |
| Redirect with `Authorization` to another host | SA-7 | probe P04 redirect lines (#73), not yet run |
| A foreign script can (or cannot) call `Global` UI handlers with its own arguments; host listed in `getPlayers`/`getSpectators` | SA-2 | owner desktop probe |
| `keys.json` ACL on Windows; Keychain item access list on macOS | SA-8 | connector.md C-4 |

## Suggested follow-up issues

| Title | Finding |
| --- | --- |
| Connector: require a user-presence step (pairing code) for settings changes from non-browser clients | SA-3 |
| Connector: migrate and delete a leftover `keys.json` when the OS credential store is available | SA-5 |
| Probe: TTS WebRequest redirect behaviour with an `Authorization` header | SA-7 |
| Connector: refuse implausibly short API keys | SA-10 |
| CI: scan release archive contents and git history for key shapes | SA-9 |
| Chat features: filter model text against seat-private strings before any chat output (done for #16; keep for any new chat path) | SA-11 |
