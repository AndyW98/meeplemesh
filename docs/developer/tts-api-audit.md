# TTS API audit: stable/beta APIs and the local editor bridge

Issue: #1 (iteration 1). Feeds: #2, #3, #4, #5, #7, #33.
Audit date: 2026-12-06. Status: **desk audit complete; no in-game probe has
been run.** Nothing below is labelled "verified".

## How to read this document

### Labels

| Label | Meaning |
| --- | --- |
| **verified** | Actually run in TTS (or CI) with the evidence recorded. *No finding has this label yet.* |
| **mocked** | Run against stubs or local stand-ins, not TTS. |
| **documented only** | Stated in a primary source listed below, not run. |
| **unverified** | Not stated by any primary source, or inferred. Needs a probe before anything depends on it. |

### TTS version and branch

None of the sources states which Tabletop Simulator build it describes. Unless a
row says otherwise, every finding applies to:

- **Version:** not stated by the source (the public API docs as of source commit
  `82e567b`, 2026-01-29).
- **Branch:** stable. The docs describe the released game. They contain no
  beta-branch material apart from the VR page (see [BETA-1](#7-beta-features-and-mcp-tooling)).

The version column in each table repeats this as **"unstated / stable"**. The
owner records the real version and branch for every probe run (probe M1).

### Sources

The documentation websites were not reachable from the audit environment, so
the official docs were read from their public source repositories. Each
finding links to the public page that is built from that source.

| Short name | Public URL | Source repository and commit |
| --- | --- | --- |
| API docs | <https://api.tabletopsimulator.com/> | `Berserk-Games/Tabletop-Simulator-API` @ `82e567b` (2026-01-29) |
| Knowledge Base (KB) | <https://kb.tabletopsimulator.com/> | `Berserk-Games/Tabletop-Simulator-Knowledge-Base` @ `709608e` (2026-01-04) |
| Official Atom plugin | <https://github.com/Berserk-Games/atom-tabletopsimulator-lua> | same repository @ `be217b8` (2025-12-24), file `lib/tabletopsimulator-lua.coffee` |
| MoonSharp (interpreter) | <https://github.com/moonsharp-devs/moonsharp> | same repository @ `fbd0367` (2026-10-14). **Secondary:** which MoonSharp version TTS embeds is not documented. |

"API docs @82e567b" and "KB @709608e" in the tables mean the docs source
commit above.

### Probes

Every runtime claim that needs in-game confirmation names a probe (P01 to P08,
M1 to M7, plus P10, written for issue #7 as
`tools/probes/p10_object_events.lua` but not yet run) in
[`tools/probes/`](https://github.com/AndyW98/meeplemesh/blob/main/tools/probes/README.md). The probes have
**not been run**. Their results table is pre-filled "not yet run".

---

## 1. Lua runtime

Decides how #2 bundles modules and which Lua version its tests run.

| ID | Finding | Source | Version / branch | Label | Probe |
| --- | --- | --- | --- | --- | --- |
| LUA-1 | TTS Lua is "*based on* Lua 5.2"; features from later Lua versions cannot be used. The interpreter is MoonSharp (the library list names "Dynamic package (introduced by MoonSharp)" and the `_MOONSHARP` constant). | [Lua in TTS: Lua Version](https://api.tabletopsimulator.com/lua-in-tabletop-simulator/#lua-version), API docs @82e567b | unstated / stable | documented only | P01 reports `_VERSION`, `_MOONSHARP.version` |
| LUA-2 | Only a subset of the standard libraries is loaded "to provide a safe sandbox": Basic, Bit32, Coroutine, Dynamic, ErrorHandling (`pcall`, `xpcall`), GlobalConsts, Math, Metatables, OS_Time (`os.clock`, `os.difftime`, `os.date`, `os.time` only), String, Table, TableIterators. | [Lua in TTS: Standard Libraries](https://api.tabletopsimulator.com/lua-in-tabletop-simulator/#lua-standard-libraries), API docs @82e567b | unstated / stable | documented only | P01 |
| LUA-3 | **`require` is not available.** Neither `package`/`require` nor MoonSharp's `LoadMethods` group (`load`, `loadfile`, `dofile`, `require`) is in the documented list. The list matches MoonSharp's `CoreModules` flag names exactly, and `LoadMethods` is the flag that holds `require`. | TTS list as LUA-2; MoonSharp `src/MoonSharp.Interpreter/Modules/CoreModules.cs` @fbd0367 | unstated / stable | documented only (by omission) | P01 checks `require`, `package`, `load`, `loadstring`, `loadfile`, `dofile` |
| LUA-4 | **`io` is not available** (MoonSharp `IO` group not listed). | as LUA-2 / LUA-3 | unstated / stable | documented only (by omission) | P01 |
| LUA-5 | **`os` is partial:** only the four time functions. `os.getenv`, `os.execute`, `os.remove` etc. (MoonSharp `OS_System`) are not listed. `debug` is not listed. | as LUA-2 / LUA-3 | unstated / stable | documented only (by omission) | P01 |
| LUA-6 | **`coroutine` is available.** | as LUA-2 | unstated / stable | documented only | P01 resumes and yields a coroutine |
| LUA-7 | **`string.format` is available** (String package). MoonSharp implements it with the KopiLua port of the C implementation; exact format-specifier support in TTS's build is not documented. | as LUA-2; MoonSharp `CoreLib/StringModule.cs` @fbd0367 | unstated / stable | documented only (exists); unverified (specifiers) | P01 formats `%d %5.2f %s %x %q %%` |
| LUA-8 | MoonSharp is "99% compatible with Lua 5.2 (with the only unsupported feature being weak tables support)". Strings are .NET strings in MoonSharp, so byte-level behaviour of `#` and `string.byte` on UTF-8 text may differ from reference Lua. | MoonSharp `README.md` @fbd0367 (secondary) | unstated / stable | unverified for TTS | P01 checks weak tables, `#` of a UTF-8 string, `goto`, number limits |
| LUA-9 | **Script size limits are not documented** (neither Global nor object scripts, nor UI XML). | No statement found in API docs @82e567b or KB @709608e | unstated / stable | unverified | P02 (object scripts up to 4 MiB); M6 (Global script via Save & Play, after #2) |
| LUA-10 | TTS accepts non-standard "lambda-style" `\|x\| expr` syntax. Standard Lua tooling and runtimes cannot parse it. | [Lua in TTS: Lambda-Style Functions](https://api.tabletopsimulator.com/lua-in-tabletop-simulator/#lambda-style-functions), API docs @82e567b | unstated / stable | documented only | none needed: SDK must not use it |
| LUA-11 | The global `JSON` class encodes and decodes strings, numbers and tables; it cannot encode Object references (use GUIDs). | [JSON](https://api.tabletopsimulator.com/json/), API docs @82e567b | unstated / stable | documented only | P01 round-trips a nested table with UTF-8 text and checks `JSON.encode({})` |
| LUA-12 | `type()` of the API globals `WebRequest`, `Wait`, `Time`, `UI`, `Player` and of player instances passed to UI handlers is `userdata`, not `table`; `JSON` and `Vector` are tables. A `type(x) == "table"` check therefore rejects the real API (the host panel ignored every click and no request could be sent). SDK code uses `sdk/tts_api.lua`; test stubs are userdata. | In-game diagnostic print, 2026-12-06 | v20.0.2 / public beta | verified (beta only) | Recheck on stable |
| LUA-12 | The official Atom plugin bundles multi-file projects editor-side: it replaces `#include <file>` lines and bundles `require()` calls with the `luabundle` library before sending scripts to TTS. This is consistent with LUA-3 (no runtime `require`). | Official Atom plugin `lib/tabletopsimulator-lua.coffee` @be217b8 (settings `includeOtherFiles`, `bundleFiles`) | unstated / stable | documented only (source code) | none |

**Consequences for #2:** build a single bundled script per target (Global, and
any object scripts) with a reproducible bundler; do not rely on `require`,
`io`, `os.getenv`, `load` or `debug` at runtime; run unit tests on Lua 5.2 (and
optionally a MoonSharp-based runner later), and lint for 5.2 with the TTS
globals declared. Keep script size measured in the build output until P02/M6
give a limit.

## 2. WebRequest

Decides the #3 transport and the #33 update checks.

| ID | Finding | Source | Version / branch | Label | Probe |
| --- | --- | --- | --- | --- | --- |
| WR-1 | Methods: `WebRequest.get`, `post` (form, `application/x-www-form-urlencoded`), `put` (UTF-8 body as `application/octet-stream`), `delete`, `head`, and `custom(url, method, download, data, headers, callback)` for any method. Each returns a Web Request Instance. | [WebRequest manager](https://api.tabletopsimulator.com/webrequest/manager/), API docs @82e567b | unstated / stable | documented only | P04 |
| WR-2 | **Custom headers:** `custom` takes a `headers` table whose keys and values must be strings. The official example sends an `Authorization` header. | [WebRequest manager: custom](https://api.tabletopsimulator.com/webrequest/manager/#custom) | unstated / stable | documented only | P04 (dummy `Authorization`, probe server reports presence and length only) |
| WR-3 | **JSON bodies:** `custom` sends `data` as the body; the official example sends `JSON.encode(...)` with `Content-Type: application/json`. | as WR-2 | unstated / stable | documented only | P04 |
| WR-4 | Body encoding for `custom` is not stated (only `put` says UTF-8). | as WR-1 | unstated / stable | unverified | P04 sends a 22-byte UTF-8 body and reads a UTF-8 response |
| WR-5 | **HTTP 4xx/5xx are not request errors.** `is_error` is only set when the request fails to complete; check `response_code`. Whether the error body is readable in `text` is not stated. | [WebRequest instance](https://api.tabletopsimulator.com/webrequest/instance/) (`error`, `is_error`, `response_code`) | unstated / stable | documented only (classification); unverified (error body) | P04 (400/401/403/404/429/500/503) |
| WR-6 | Response headers: `getResponseHeader(name)` and `getResponseHeaders()`. Header-name case handling is not stated. | as WR-5 | unstated / stable | documented only | P04 |
| WR-7 | **Error reporting:** `is_error`, `error` (reason string), `is_done`. Callback is called "when the request completes (or fails)". | as WR-1, WR-5 | unstated / stable | documented only | P04 (closed port, invalid host) |
| WR-8 | `download` must be `true` to read `text`. | [WebRequest manager: custom](https://api.tabletopsimulator.com/webrequest/manager/#custom) | unstated / stable | documented only | P04 (`download=false`) |
| WR-9 | **Requests run on the host's machine only** ("from the game host's computer only"). `localhost` therefore means the host's machine. | [WebRequest manager](https://api.tabletopsimulator.com/webrequest/manager/) intro | unstated / stable | documented only | P04 (server on host logs the call); M5 (after host migration) |
| WR-10 | **Timeouts:** no timeout parameter or default is documented. | No statement in WebRequest pages @82e567b | unstated / stable | unverified | P05 (60/120/300 s delays) |
| WR-11 | **Cancellation:** `dispose()` lets you "*try* abort a request and dispose of it early"; requests are disposed automatically after completion. Whether the callback still fires after `dispose()` is not stated. | [WebRequest instance: dispose](https://api.tabletopsimulator.com/webrequest/instance/) | unstated / stable | documented only (best-effort abort); unverified (callback) | P05 |
| WR-12 | **Concurrency:** nothing documents whether several requests run in parallel or a limit. | none | unstated / stable | unverified | P05 (8 parallel 2 s requests) |
| WR-13 | Requests are asynchronous (callback-based). Whether a pending request blocks rendering is not stated. | as WR-1 | unstated / stable | documented only (callback API); unverified (no frame blocking) | P05 counts frames |
| WR-14 | **Response size limit:** not documented. | none | unstated / stable | unverified | P06 (1 KiB to 32 MiB) |
| WR-15 | **Streaming:** no incremental-body callback is documented; the callback fires on completion. `download_progress` (0 to 1) exists. Whether `text` can be read while in progress is not stated. | [WebRequest instance](https://api.tabletopsimulator.com/webrequest/instance/) | unstated / stable | documented only (no streaming API); unverified (partial text) | P06 polls a chunked response |
| WR-16 | **`localhost` / `127.0.0.1`:** not documented either way. | none | unstated / stable | unverified | P04 |
| WR-17 | **LAN hosts** (local model servers on another machine): not documented. | none | unstated / stable | unverified | P04 (`LAN_BASE_URL`) |
| WR-18 | **HTTPS:** both official examples use `https://api.github.com/...`. Certificate validation behaviour and TLS versions are not documented. | [WebRequest manager](https://api.tabletopsimulator.com/webrequest/manager/) examples | unstated / stable | documented only (by example) | P04 (`HTTPS_URL`, owner-chosen) |
| WR-19 | **Plain `http://`** (most local model servers): not documented. Some engines block cleartext HTTP by default, so this must be tested before #3 promises local endpoints. | none | unstated / stable | unverified | P04 (probe server is plain HTTP) |
| WR-20 | Redirects: `url` keeps the initial URL after a redirect (so redirects are followed). Whether a custom `Authorization` header is re-sent after a redirect to another host is not documented (audit SA-7). | [WebRequest instance: url](https://api.tabletopsimulator.com/webrequest/instance/) | unstated / stable | documented only; **probe not yet run** | P04 redirect lines (301/302/303/307/308, same and other host; #73) |
| WR-21 | Whether a custom `User-Agent` header is honoured is not documented (the GitHub API that #33 uses expects one). | none | unstated / stable | unverified | P04 |
| WR-22 | **Network access prompt:** TTS v20.0.2 beta holds a script's request to a new address until the host answers a "Network access" prompt, opened from a shield icon at the bottom left of the screen next to chat (seen for `127.0.0.1:8890`: the test waited about 48 s, then finished once allowed; #58). A prompt appeared for that port although another loopback port had been used in earlier runs, so approval looks per host and port (unverified). The WebRequest API documents only `is_done`, `is_error`, `error`, `response_code` and the progress fields: no pending-approval or denied state, and what a script sees after a denial is not documented. MeepleMesh shows a conditional hint with host and port while a test or Connector search is pending. | [WebRequest instance](https://api.tabletopsimulator.com/webrequest/instance/) (no such state); in-game observation, 2026-12-06 | v20.0.2 / public beta | prompt observed (beta only); denial behaviour unverified | #58 test record |

**Consequences for #3 and #5:** use `WebRequest.custom` with JSON body and
headers; classify transport errors from `is_error` and HTTP errors from
`response_code`; implement timeouts in Lua with `Wait.time` and treat late
callbacks as stale (needed anyway by #5); treat `dispose()` as best-effort; no
streaming; never put a key in the URL (the `url` field and error strings may be
logged). Local endpoints are blocked on WR-16/WR-19 results.

## 3. External Editor API

Decides the #2 local deploy tool.

| ID | Finding | Source | Version / branch | Label | Probe |
| --- | --- | --- | --- | --- | --- |
| EE-1 | Editor and TTS talk over **two localhost TCP connections**; all messages are JSON. | [External Editor API](https://api.tabletopsimulator.com/externaleditorapi/), API docs @82e567b | unstated / stable | documented only | P08 |
| EE-2 | **Ports:** the **editor listens on 39998**; **TTS listens on 39999**. The official Atom plugin uses `domain = 'localhost'`, `clientport = 39999` (connects to TTS) and `serverport = 39998` (its own server, bound to `localhost`). | as EE-1 ("Atom as the Server", "Tabletop Simulator as the Server"); Atom plugin @be217b8 lines 21 to 23 and `startServer` | unstated / stable | documented only | P08 (round trip); M2 |
| EE-3 | **Bind address** of TTS's 39999 listener (loopback only, or all interfaces) is not documented. The docs only say "localhost TCP connections". Our own tools can bind and connect to `127.0.0.1` only; TTS's side must be checked. | as EE-1 | unstated / stable | unverified | M2 (`netstat`/`ss`/`lsof`) |
| EE-4 | **TTS to editor (port 39998):** 0 pushing new object, 1 loading a new game (all scripts and UI XML; also the reply to "get scripts"), 2 print/debug, 3 error, 4 custom message (`sendExternalMessage`), 5 return value of executed code, 6 game saved, 7 object created. | as EE-1 | unstated / stable | documented only | P08 |
| EE-5 | **Editor to TTS (port 39999):** 0 get Lua scripts (reply arrives as message 1 on 39998, not on the same connection), 1 save & play, 2 custom message, 3 execute Lua code. | as EE-1 | unstated / stable | documented only | P08 (sends 0 and 2 only) |
| EE-6 | Custom message (2) is delivered to `onExternalMessage(data)`; `customMessage` must be a table or the event is not triggered. | as EE-1; [Events: onExternalMessage](https://api.tabletopsimulator.com/events/#onexternalmessage) | unstated / stable | documented only | P08 |
| EE-7 | **Save & Play (1)** updates script **and** UI XML for every listed object; a missing `script` or `ui` key **deletes** that script or UI. Objects not listed are untouched. TTS then reloads the game and sends message 1 back. | as EE-1 | unstated / stable | documented only | M7 |
| EE-8 | **Execute Lua Code (3)** runs an arbitrary Lua string in Global or an object's script. Any local process that can reach port 39999 can therefore run code in the loaded game. | as EE-1 | unstated / stable | documented only | none: MeepleMesh must never send it |
| EE-9 | Message framing (delimiters) is not documented. The Atom plugin accumulates received data until it parses as one JSON document. | Atom plugin @be217b8 (`socket.on 'data'` handlers) | unstated / stable | documented only (source code); unverified for TTS | P08 helper parses concatenated JSON |
| EE-10 | No authentication is described for either port. | as EE-1 (absence) | unstated / stable | unverified | M2 |
| EE-11 | Every `print()` and every Lua error is forwarded to whatever listens on 39998. | as EE-1 (messages 2 and 3) | unstated / stable | documented only | P08 |
| EE-12 | **Objects without a script are ignored by Save & Play** (and, per the same observation, absent from the reply to Get Lua Scripts). The tool therefore cannot deploy to a fresh block until it has any script; the user primes it with a one-line placeholder `-- MeepleMesh controller` (`tts_deploy.py --controller`, #92). Observed once by the owner in TTS (Root test of v1.5.0); not in the official docs. | owner's in-game test 2026-12-07 (iteration-4.1 ticket #92) | unstated | observed once, not reproduced | owner re-check (see #92 checklist) |

**Keeping it localhost-only:** our deploy tool and probe helper connect only to
`127.0.0.1:39999` and bind only `127.0.0.1:39998` (refusing anything else).
Whether TTS itself listens only on loopback is **unverified** (EE-3); until M2
is run, assume it might not, and recommend a host firewall rule blocking
inbound 39999 from other machines.

## 4. Script injection and persistence

| ID | Finding | Source | Version / branch | Label | Probe |
| --- | --- | --- | --- | --- | --- |
| SP-1 | Lua scripts are stored **as plain text in the save's .json** (also for Workshop uploads). The save format has `LuaScript`, `LuaScriptState` and `XmlUI` at the top level and on every object. | [API intro](https://api.tabletopsimulator.com/) ("Lua scripts are stored in the .json file of the save game as a plain text string"); [KB: Save File Format](https://kb.tabletopsimulator.com/custom-content/save-file-format/), KB @709608e | unstated / stable | documented only | P03, P07 (`scan_save.py`) |
| SP-2 | The Global script is addressed as GUID `"-1"`; object scripts by object GUID. | [External Editor API](https://api.tabletopsimulator.com/externaleditorapi/) message examples | unstated / stable | documented only | P08 |
| SP-3 | **Global `onSave`** runs on manual save, auto-save **and every rewind checkpoint (by default every 10 seconds)**; it must be fast. Object `onSave` also runs when the object must save mid-game (e.g. enters a container). Its return value is the single `script_state` string. | [Events: onSave](https://api.tabletopsimulator.com/events/#onsave), API docs @82e567b | unstated / stable | documented only | P03 logs onSave timing |
| SP-4 | `onLoad(script_state)` gets the previous `onSave` value, or `""` if none. Global `onLoad` also runs when a user rewinds. | [Events: onLoad](https://api.tabletopsimulator.com/events/#onload) | unstated / stable | documented only | P03 |
| SP-5 | **`script_state` size limit:** not documented. | none | unstated / stable | unverified | P03 (64 KiB to 32 MiB) |
| SP-6 | "Save & Play" (in-game editor or Atom) does **not** call `onSave`; it reloads the game and discards non-scripting changes since the last load or save. The overview says Save and Play "commit[s] your changes to your save file and reload[s]". | [Events: onSave](https://api.tabletopsimulator.com/events/#onsave) warning; [Overview](https://api.tabletopsimulator.com/overview/) | unstated / stable | documented only; owner saw controller settings lost after Save & Play in the Root test (2026-12-07, #91), consistent with this row | M7 |
| SP-7 | **Working on a local copy:** load the subscribed mod, then Games > Save & Load > **Create** to save your own copy ("set it up with your own additions and just save it"); load and modify only that save. Saves live in `Documents/My Games/Tabletop Simulator` (Windows), `~/Library/Tabletop Simulator` (macOS), `~/.local/share/Tabletop Simulator` (Linux). | [KB: Steam Workshop](https://kb.tabletopsimulator.com/custom-content/steam-workshop/); [KB: Save & Load](https://kb.tabletopsimulator.com/getting-started/games-save-load/); [KB: Technical Info](https://kb.tabletopsimulator.com/getting-started/technical-info/#save-game-data-location), KB @709608e | unstated / stable | documented only | M7 |
| SP-8 | Object `memo` is a free string field "Tabletop Simulator saves". | [Object: memo](https://api.tabletopsimulator.com/object/#memo) | unstated / stable | documented only | P07 |
| SP-9 | Scripts can be set at runtime with `setLuaScript` or in `spawnObjectData({data = {LuaScript = ...}})`. | [Object](https://api.tabletopsimulator.com/object/) (`setLuaScript`); [Base: spawnObjectData](https://api.tabletopsimulator.com/base/#spawnobjectdata) | unstated / stable | documented only | P02 |
| SP-10 | Whether an editor-API Save & Play writes the save **file on disk** (and which file), or only the loaded game, is ambiguous ("commit ... to your save file" vs. "reloads the save file"). | [Overview](https://api.tabletopsimulator.com/overview/); [External Editor API: Save & Play](https://api.tabletopsimulator.com/externaleditorapi/#save-play) | unstated / stable | unverified | M7 |

**Rules for #2 deploy:** only after a **local save** (never the subscribed
Workshop item) is loaded; always send both `script` and `ui` for every object
listed (EE-7); use messages 0 and 1 only, never 3; tell the user to save
manually afterwards until M7 settles SP-10.

## 5. UI and private information

| ID | Finding | Source | Version / branch | Label | Probe |
| --- | --- | --- | --- | --- | --- |
| UI-1 | XML UI elements take a `visibility` attribute: `Host`, `Admin` (promoted players and host), player colours, or teams, pipe-separated. "An element is always treated as inactive to players not specified." | [UI attributes: General](https://api.tabletopsimulator.com/ui/attributes/#general-attributes), API docs @82e567b | unstated / stable | documented only | P07, M4 |
| UI-2 | Whether a hidden element's XML and attribute values are still **sent to** the clients it is hidden from is not documented ("treated as inactive" describes display, not transmission). | as UI-1 | unstated / stable | unverified (not observable from Lua; needs traffic inspection) | M4 (visual only) |
| UI-3 | The text typed into an XML `InputField` "can't be obtained outside of" the arguments passed to `onValueChanged` / `onEndEdit`. Handlers receive `(player, value, id)`, so the host can tell who typed. | [UI input elements: InputField](https://api.tabletopsimulator.com/ui/inputelements/#inputfield); [UI: Inputs](https://api.tabletopsimulator.com/ui/#inputs) | unstated / stable | documented only | P07 |
| UI-4 | `onValueChanged` fires on **every change** (each keystroke); `onEndEdit` fires once when the field is deselected. | as UI-3 | unstated / stable | documented only | P07 |
| UI-5 | **Masking:** `InputField` documents no password or masking attribute (only `lineType`, `characterValidation`, `characterLimit`, `readOnly` etc.). | as UI-3 | unstated / stable | documented only (absence); P07 tries an undocumented `contentType="Password"` | P07 |
| UI-6 | `UI` functions change the **runtime** UI, not the original XML; the docs say to use `onSave`/`onLoad` for anything that should persist. So runtime values are presumably not saved, but this is inferred. | [UI](https://api.tabletopsimulator.com/ui/) attention box | unstated / stable | documented only (runtime vs. original); unverified (not saved) | P07 + `scan_save.py` |
| UI-7 | Object buttons and inputs (`createButton`, `createInput`) attach to a physical object and take no visibility option in their documented parameters; inputs carry a `value` string. Who can see them, and whether `value` is saved or synced, is not documented. | [Object: createInput / editInput](https://api.tabletopsimulator.com/object/#createinput) | unstated / stable | unverified | P07 |
| UI-8 | **Messages:** `print()` goes to chat "that only the host is able to see"; `printToColor` / `broadcastToColor` (and `Player.print` / `Player.broadcast`) target one colour; `printToAll` / `broadcastToAll` target everyone. | [Base](https://api.tabletopsimulator.com/base/) (`print`, `printToColor`, `broadcastToColor`, `printToAll`); [Player instance](https://api.tabletopsimulator.com/player/instance/) | unstated / stable | documented only | P07, M4 |
| UI-9 | **Log visibility conflict:** the API says `log()` writes to "the *host's* System Console", but the KB says the `~` log tab "is visible to all connected players in multiplayer" and "can be used to display information from scripting". Treat `log()` as possibly public until probed. | [Base: log](https://api.tabletopsimulator.com/base/#log) vs. [KB: In-game communication, Log](https://kb.tabletopsimulator.com/getting-started/in-game-communication/) | unstated / stable | documented only (conflicting) | P07, M4 |
| UI-10 | **Hand zones:** `Hands.hiding` 1 = contents visible only to the owner (default), 2 = reversed, 3 = disabled; `Player.getHandObjects(i)` lists a colour's hand. Hidden zones hide contents from chosen colours; the **Black (GM) seat sees every hidden zone**. `Object.setHiddenFrom` / `setInvisibleTo` hide single objects. | [Hands](https://api.tabletopsimulator.com/hands/); [Player instance](https://api.tabletopsimulator.com/player/instance/); [Object: hide functions](https://api.tabletopsimulator.com/object/); [KB: Zone tools, Hidden Zone](https://kb.tabletopsimulator.com/game-tools/zone-tools/#hidden-zone); [KB: Player hands](https://kb.tabletopsimulator.com/host-guides/player-hands/) | unstated / stable | documented only | P07 reports `Hands.hiding` |
| UI-11 | **Notebook and notes:** notebook tabs can be owned by one colour, Grey (all) or Black (GM); hosts and promoted players can change a tab's colour. The save format includes `TabStates` ("Notepad tabs"), `Note` and `Rules` fields. GM notes on objects are visible only to Black. | [KB: Notebook](https://kb.tabletopsimulator.com/player-guides/notebook/); [Notes](https://api.tabletopsimulator.com/notes/); [KB: Save File Format](https://kb.tabletopsimulator.com/custom-content/save-file-format/); [Object: getGMNotes](https://api.tabletopsimulator.com/object/) | unstated / stable | documented only | P07 + `scan_save.py` |
| UI-12 | `onChat(message, sender)` can return `false` to hide a message; teams have a private Team chat tab. | [Events: onChat](https://api.tabletopsimulator.com/events/#onchat); [KB: In-game communication](https://kb.tabletopsimulator.com/getting-started/in-game-communication/) | unstated / stable | documented only | none planned |
| UI-13 | **Promoted players** "cannot control/change any scripting", but the `Admin` visibility target includes them. The host can hand over hosting ("Give Host"). | [KB: Player roles](https://kb.tabletopsimulator.com/getting-started/player-roles/); UI-1 source | unstated / stable | documented only | M5 |
| UI-14 | For dropdowns the docs advise setting `value` from script "to make sure that the dropdown selection is consistent across clients", which suggests UI input state is held per client unless a script sets it. | [UI input elements: Dropdown](https://api.tabletopsimulator.com/ui/inputelements/#dropdown) | unstated / stable | documented only (hint); unverified | M4 |
| UI-15 | `UI.setValue(id, text)` changes a `Text` element's text but **not a `Button`'s label**: the button keeps its XML text (the Connection button read "mode", seat buttons "Empty" for AI seats, the AI button "Start AI" while the AI ran; #56). `UI.setAttribute(id, "text", label)` relabels a button. SDK sections set button labels with the `text` attribute; `tests/spec/ui/global_ui_spec.lua` fails on any `setValue` to a `Button`. | In-game observation, 2026-12-06 | v20.0.2 / public beta | setValue: observed (beta only); text attribute: verified in game (beta only, #56) | Recheck on stable |

### Known leak paths

| # | Path | What can leak | Evidence | Label |
| --- | --- | --- | --- | --- |
| L1 | **Save file** (.json on disk, auto-saves, Steam Cloud, Workshop upload) | Script source, every `onSave` return value, `XmlUI`, object `memo`, notes, notebook tabs with their body text (including colour-private ones: `TabState` stores `body` and `color`), object descriptions. GM notes are not listed in the KB save format (unverified). | SP-1, SP-3, SP-8, UI-11 | documented only |
| L2 | **Rewind history** | Everything `onSave` returns, captured every ~10 s | SP-3 | documented only |
| L3 | **Script source** (save file; editor API message 1 to any 39998 listener) | Anything hard-coded in a script | SP-1, EE-4 | documented only |
| L4 | **Chat** | `printToAll` / `broadcastToAll` text; anything a player types into chat (a key typed into chat reaches every player) | UI-8, UI-12 | documented only |
| L5 | **Log** (`~` tab) | `log()` output, possibly visible to all players | UI-9 | documented only (conflicting) |
| L6 | **External editor port 39998** | Every `print()` and Lua error message, and all scripts on "get scripts" | EE-4, EE-11 | documented only |
| L7 | **External editor port 39999** | Any local process can run Lua (message 3) and read in-memory values | EE-8, EE-10 | documented only |
| L8 | **Network sync of UI** | XML and attribute values of elements hidden by `visibility` may still be transmitted to clients | UI-2 | unverified |
| L9 | **Input fields** | Typed text in XML inputs (UI-6) and object inputs (UI-7) may be saved or synced | UI-6, UI-7 | unverified |
| L10 | **Notebook / notes / GM notes** | Private to a colour on screen, but stored in the save; Black sees GM notes and hidden zones | UI-10, UI-11 | documented only |
| L11 | **Promoted players and host migration** | `Admin`-visible UI shows to promoted players; after "Give Host" scripts and WebRequests may run on another machine | UI-1, UI-13, WR-9 | documented only (roles); unverified (migration) |
| L12 | **Request URLs and error strings** | `url` is readable on the request instance and may appear in error text or logs | WR-7, WR-20 | documented only |

## 6. Secret handling decision (provider API keys)

**Decision: a provider key is never stored by TTS. It lives only in host Lua
memory for the current session, or, preferably, outside TTS entirely.**

1. **Preferred, all cloud providers: local credential proxy.** The key stays in
   a small proxy on the host machine (outside TTS); TTS calls
   `http://127.0.0.1:<port>` with no key. This removes L1 to L12 for the key.
   Depends on WR-16 and WR-19 (P04). The proxy is already an optional
   component in `docs/ARCHITECTURE.md`.
2. **Local models without a key** need nothing secret.
3. **Fallback, in-TTS entry (memory only, re-entered each session):** a
   `visibility="Host"` XML `InputField` with `onEndEdit` only (never
   `onValueChanged`), whose handler stores the value in a Lua local and
   immediately clears the field. Rules:
   - never returned from `onSave`, never in `memo`, notes, notebook, object
     inputs, chat, `print`, `log` or `sendExternalMessage`; never in a URL;
     redacted from every error and status message;
   - lost on load, rewind, Save & Play or host change, and must be re-entered
     (host change behaviour unverified, M5);
   - the UI shows a warning that the field may not be masked and that other
     local processes on the host can reach TTS's editor port.

**Why:** the docs show that scripts, `onSave` output (every ~10 s), UI XML,
memo, notes and notebook tabs all end up in the save file (L1, L2, L3, L10);
`log()` may be public (L5); there is no documented masked input (UI-5); and it
is not documented whether hidden UI or typed input is synced to clients or
saved (L8, L9). Only a value that never leaves a Lua variable on the host
avoids every documented persistence path.

**Gate:** the in-TTS fallback is **no-go until P07 is run**. If P07 shows that
typed XML input reaches the save file or other clients, #4 ships only the
proxy path for keys. Until then, #4 should implement the key field behind this
gate, and #3 tests must keep proving the key never appears in logs, errors,
`onSave` output or recorded requests.

## 7. Beta features and MCP tooling

| ID | Finding | Source | Version / branch | Label | Probe |
| --- | --- | --- | --- | --- | --- |
| BETA-1 | The API docs and KB sources contain **no beta-branch documentation and no MCP (Model Context Protocol) or AI tooling**. The only "beta" page is "VR Beta". The patch notes page linked from the docs navigation (<https://www.tabletopsimulator.com/news/patch-notes>) could not be read from the audit environment. | API docs @82e567b (full-text search for `beta`, `mcp`); KB @709608e | beta: not documented | unverified | M3 |
| BETA-2 | How the beta branch differs from stable (WebRequest, editor API, Lua runtime) is not documented. | none | beta: not documented | unverified | M3 reruns P01 and P04 on beta |

**Decision:** beta features and MCP tooling are **not used** in iteration 1 and
are **not a runtime dependency** (as `docs/ARCHITECTURE.md` already says). If
M3 finds a documented MCP or editor tool on beta, it may be added later as an
**optional development extra** for #2's tooling, behind a flag, after its
behaviour is probed on both branches.

---

## 8. Decisions (go / no-go)

| # | Decision | Label | Feeds |
| --- | --- | --- | --- |
| D1 | **GO: bundle modules at build time** into one script per target; no runtime `require`/`load`/`io`. | documented only (LUA-2, LUA-3, LUA-12) | #2 |
| D2 | **GO: Lua 5.2 for tests and lint**, TTS globals declared, no lambda syntax, no 5.3+ features; MoonSharp differences tracked by P01. | documented only (LUA-1, LUA-8, LUA-10) | #2 |
| D3 | **NO-GO (until probed): assuming any script or `script_state` size limit.** Build reports bundle size; `onSave` payload stays small. | unverified (LUA-9, SP-5) | #2, #5 |
| D4 | **GO: deploy through the External Editor API, messages 0 and 1 only**, loopback only, local save only, always sending `script` and `ui`. Manual paste is the documented fallback. | documented only (EE-1 to EE-7) | #2 |
| D5 | **NO-GO: editor API message 3 (Execute Lua Code)** in any MeepleMesh tool. | documented only (EE-8) | #2 |
| D6 | **GO: `WebRequest.custom` transport** with JSON body and custom headers; transport errors from `is_error`, HTTP errors from `response_code`. | documented only (WR-1 to WR-8) | #3 |
| D7 | **GO: Lua-side timeouts with stale-response discard**; `dispose()` is best-effort only. | documented only (WR-10, WR-11); timing unverified | #3, #5 |
| D8 | **NO-GO: streaming responses.** Use non-streaming requests. | documented only (WR-15) | #3 |
| D9 | **BLOCKED: local endpoints over plain HTTP (localhost/LAN).** Keep the code path; mark "untested" until P04. | unverified (WR-16, WR-17, WR-19) | #3, #4 |
| D10 | **GO: Host-only configuration panel** via XML `visibility="Host"` (not `Admin`). Its privacy against network sync is unverified. | documented only (UI-1, UI-13); unverified (UI-2) | #4 |
| D11 | **NO-GO: masked key field** (no documented masking). Show a warning instead. | documented only (UI-5) | #4 |
| D12 | **GO: secrets memory-only or via local proxy** (section 6). In-TTS key entry is gated on P07. | documented only; gate unverified | #3, #4 |
| D13 | **GO: persist non-secret settings via Global `onSave` JSON**, small and fast. | documented only (SP-3, SP-4) | #4 |
| D14 | **GO: per-seat private messages via `broadcastToColor` / `printToColor`**; **NO-GO for `log()` and `printToAll` carrying private or seat data**. | documented only (UI-8, UI-9) | #5 |
| D15 | **GO: invalidate in-flight requests on load/rewind**; Global `onLoad` runs on rewind too. | documented only (SP-4) | #5 |
| D16 | **GO with conditions: update checks via `WebRequest.get` over HTTPS** (GitHub API documented by example); custom `User-Agent` and the Steam Workshop endpoint unverified, Workshop checks stay off. | documented only (WR-18); unverified (WR-21) | #33 |
| D17 | **NO-GO: beta or MCP features as dependencies**; optional extra at most, after M3. | unverified (BETA-1, BETA-2) | #2 |
| D18 | **GO: key the board map by GUID string and resolve through `getObjectFromGUID` on use.** Never hold Object references across frames, loads or state changes; the lookup returns `nil` for a GUID that no longer exists, so every use must handle `nil`. | documented only (OBJ-1 to OBJ-3) | #7 |
| D19 | **GO with conditions: tolerate GUID changes.** A state change produces a new object with a new GUID (OBJ-7); whether GUIDs survive load, rewind, Save & Play or copy/paste is unverified (OBJ-5, OBJ-6), so the map is rebuilt on `onLoad` and mismatches are reconciled rather than assumed impossible. | documented only (OBJ-7); unverified (OBJ-5, OBJ-6) | #7 |
| D20 | **GO with conditions: every scripted move runs inside an explicit suppression guard** (a queue of GUID plus expected transform), because the docs never state whether object events fire for scripted moves or what player they carry (EVT-15, EVT-16). Drop the guard only if P10 shows events do not fire. | unverified (EVT-15, EVT-16) | #7 |
| D21 | **NO-GO: relying on cancellation to filter human moves.** `onObjectDrop` and `onObjectPickUp` document no return value, `onPlayerAction`'s action list has no drop action, and `tryObjectEnterContainer` receives no player. Only `onPlayerAction` and the `try*` handlers cancel, so a veto is a guard, not the proposal mechanism. | documented only (EVT-2, EVT-10 to EVT-12) | #7 |
| D22 | **GO: record a human move as a proposal keyed by GUID plus the event's player colour**, and never treat a colour as a person identity: colours are seats and can change (OBJ-9). `steam_id` is available only where a Player object is passed (EVT-10). | documented only (OBJ-9, EVT-10) | #7 |
| D23 | **GO with conditions: use `interactable = false`, not `locked`, to keep players off objects during scripted animation.** The docs state other objects can still interact with a non-interactable object, but do not state how lock affects player pick-up. | documented only (OBJ-10); unverified (OBJ-11) | #7 |

## 9. Blockers

1. **No in-game verification.** TTS cannot run in the audit environment; every
   probe (P01 to P08, M1 to M7, P10) needs the owner's machine. Results stay
   "not yet run" in `tools/probes/README.md`.
2. **Multiplayer checks need a second client** (P07 multiplayer rows, M4, M5).
   Without one they must be reported as blocked.
3. **Beta branch and MCP tooling are undocumented in the sources available**,
   and the official patch notes page could not be fetched (BETA-1). M3 needs
   the owner.
4. **Local model endpoints (D9) are blocked** on P04 results for
   `localhost`/LAN over plain HTTP.
5. **TTS editor-port bind address (EE-3) is unknown** until M2; the
   "localhost-only" requirement for the bridge is met on our side only.
6. **Exact TTS version** for these findings is not stated by any source (M1).

## 10. Open questions and uncertainties

- The MoonSharp version embedded in TTS is undocumented; MoonSharp behaviour
  cited here comes from the current MoonSharp source and may differ.
- The `log()` visibility conflict (UI-9) between the API docs and the KB.
- Whether `Admin` visibility, notebook tabs or hidden UI are transmitted to
  clients who cannot see them (UI-2, L8) cannot be settled by an in-game
  probe alone; it would need network inspection, which is out of scope.
- The Steam Workshop metadata endpoint and GitHub's unauthenticated rate limit
  (#33) are outside the TTS docs and were not audited here.
- **P10 (issue #7):** do the object events in section 11 fire when a script
  moves an object (`setPosition`, `setRotation`, `setPositionSmooth`,
  `setRotationSmooth`, `takeObject` / `putObject`, `spawnObject*`) or changes
  `locked` / `interactable`? Which ones, in what order, and what
  `player_color` is passed when no player acted? This decides whether an
  explicit suppression guard is needed for scripted moves (D20).
- **P10:** are GUIDs identical after save/load, rewind, Save & Play and host
  migration (OBJ-5)? Do copy/paste, state changes and `spawnObjectData` with a
  GUID that already exists produce a new GUID, the same GUID or an error
  (OBJ-6)? Is `guid` an empty string or `nil` while `spawning` is true (OBJ-1)?
- **P10:** does `onPlayerAction` fire for script-initiated actions and for
  moves that end in a drop, which is not in its action list (EVT-10)? Does
  returning `false` from its `PickUp` branch also block a scripted pick-up?
  Do `interactable = false` and `locked` stop a human picking an object up, and
  is any event emitted (OBJ-10, OBJ-11)?
- **P10 with a second client:** is each event handler called once per event, or
  once per client (EVT-18)? This needs the same two-client conditions as M4.
- **P10:** smooth-move timing is undocumented (OBJ-13). How long does
  `setPositionSmooth` take, does a second call retarget a move already in
  flight, and how often must `isSmoothMoving` be polled to see the end? This
  sets how long a suppression guard must stay up.

## 11. Objects, GUIDs and object events (issue #7)

Feeds the future `sdk/board` module, which must map TTS object GUIDs to logical
game entities, ignore object events caused by its own scripted moves, and treat
human moves as proposals that `reconcileBoard` accepts or reverts (see
`sdk/board/README.md` and "Human physical edits are proposals" in
`docs/ARCHITECTURE.md`). The API docs and KB were re-read on 2026-12-06 and are
still at the same source commits as the rest of this document (API docs
@`82e567b`, KB @`709608e`), so no row below uses a different commit. Still no
in-game probe has been run: every row is desk research only.

### Object identity and GUIDs (OBJ)

| ID | Finding | Source | Version / branch | Label | Probe |
| --- | --- | --- | --- | --- | --- |
| OBJ-1 | **A GUID is a 6-character string.** `Object.guid` is "The 6 character unique Object identifier within Tabletop Simulator. It is assigned correctly once the `spawning` member variable becomes false." `spawning` is a read-only flag for "If the Object is finished spawning", so the identifier is not reliable while an object is still spawning. | [Object: guid](https://api.tabletopsimulator.com/object/#guid), [Object: spawning](https://api.tabletopsimulator.com/object/#spawning), API docs @82e567b | unstated / stable | documented only | P10 reads `guid` before the spawn callback and after it |
| OBJ-2 | `getGUID()` returns "String of the Object's unique identifier". No page gives a format, validation rule or uniqueness scope beyond OBJ-1 (for example whether the same 6 characters may reappear in another save). | [Object: getGUID](https://api.tabletopsimulator.com/object/#getguid), API docs @82e567b | unstated / stable | documented only (return type); unverified (uniqueness scope) | P10 compares `guid` and `getGUID()` on the same object |
| OBJ-3 | `getObjectFromGUID(guid)` is a Base (global) function: "Returns Object by its GUID. Will return `nil` if this GUID doesn't currently exist." The same page says the GUID can be obtained by right-clicking an object and opening Scripting, or in a script from any Object via `getGUID()`. There is no other documented lookup by GUID. | [Base: getObjectFromGUID](https://api.tabletopsimulator.com/base/#getobjectfromguid), API docs @82e567b | unstated / stable | documented only | P10 looks up a destroyed object's GUID and expects `nil` |
| OBJ-4 | **GUIDs are in the save file.** The KB save format lists `GUID` on every `ObjectState`: "Used so objects can reference other objects, ex. joints or scripting". | [KB: Save File Format, Serialized Classes](https://kb.tabletopsimulator.com/custom-content/save-file-format/#serialized-classes), KB @709608e | unstated / stable | documented only | P10, and P07 `scan_save.py` for the field |
| OBJ-5 | **GUID stability across load is not stated.** No page says a save restores the same GUIDs, or assigns new ones. The `onLoad` example stores GUID strings and resolves them with `getObjectFromGUID` after load, which only works if they are still valid, but that is an example and not a guarantee. Rewind and Save & Play reload the game, so they are covered by the same gap. | [Events: onLoad](https://api.tabletopsimulator.com/events/#onload), API docs @82e567b | unstated / stable | unverified | P10: save, note GUIDs, load, compare; repeat after rewind and Save & Play |
| OBJ-6 | **GUID collision behaviour is not documented.** `spawnObject` takes no GUID parameter (type, position, rotation, scale, sound, snap_to_grid, callback_function). `spawnObjectData` takes a `data` table and is described as giving "complete control over all persistent properties", but no page states whether that table may contain a GUID, what a copy/paste or clone does to a GUID, or what happens if a GUID already exists. | [Base: spawnObject](https://api.tabletopsimulator.com/base/#spawnobject), [Base: spawnObjectData](https://api.tabletopsimulator.com/base/#spawnobjectdata), [Events: onPlayerAction](https://api.tabletopsimulator.com/events/#onplayeraction) (Copy, Paste), API docs @82e567b | unstated / stable | unverified | P10 spawns from `getData()` and from a hand-built table with an existing GUID |
| OBJ-7 | **A state change replaces the object.** `onObjectStateChange(object, old_state_guid)` receives "The new Object that spawned as a result of the state change" plus the previous state's GUID, and `getStates()` lists a separate `guid` per state. One logical piece that changes state therefore appears under a different GUID. | [Events: onObjectStateChange](https://api.tabletopsimulator.com/events/#onobjectstatechange), [Object: getStates](https://api.tabletopsimulator.com/object/#getstates), API docs @82e567b | unstated / stable | documented only | P10 records GUIDs before and after `setState` |
| OBJ-8 | **Container contents are data, not references.** `getObjects()` on a bag or deck returns sub-tables with `guid`, `index`, `name`, `tags`, `memo` and the script fields; the documented way to act on one is `takeObject({index = ...})` or resolving its GUID. | [Object: getObjects](https://api.tabletopsimulator.com/object/#getobjects), API docs @82e567b | unstated / stable | documented only | P10 maps a deck's contents and takes one card by index |
| OBJ-9 | **Players are identified by colour string, and colour is a seat.** Event parameters are colour strings, `Player.color` is "The player's Player Color" and `changeColor` moves a player to another seat. `Player.steam_id` is "unique to each player's Steam account" but is only reachable from a `Player` object, which only `onPlayerAction` and the player lifecycle events provide. | [Player instance: color](https://api.tabletopsimulator.com/player/instance/#color), [Player instance: steam_id](https://api.tabletopsimulator.com/player/instance/#steam_id), [Player instance: changeColor](https://api.tabletopsimulator.com/player/instance/#changecolor), API docs @82e567b | unstated / stable | documented only | P10 changes colour mid-session and checks the colour passed to later events |
| OBJ-10 | **`interactable` is the documented way to stop players touching an object.** "If the object can be interacted with by Players. Other object will still be able to interact with it." Script interaction is therefore not blocked, and no event is documented for changing the flag. | [Object: interactable](https://api.tabletopsimulator.com/object/#interactable), API docs @82e567b | unstated / stable | documented only | P10 sets `interactable = false` and tries a pick-up and a scripted `setPosition` |
| OBJ-11 | **Lock is documented only as a physics state.** `setLock` "Sets if an object is locked in place", `getLock` reports it, and `locked` is "If the object is frozen in place (preventing physics interactions)". Whether a locked object can still be picked up or moved by script, and whether locking fires an event, is not stated. | [Object: setLock](https://api.tabletopsimulator.com/object/#setlock), [Object: getLock](https://api.tabletopsimulator.com/object/#getlock), [Object: locked](https://api.tabletopsimulator.com/object/#locked), API docs @82e567b | unstated / stable | documented only (property); unverified (interaction semantics) | P10 |
| OBJ-12 | **Scripted movement API.** `setPosition(vector)` "Instantly moves an Object"; `setPositionSmooth(vector, collide, fast)` "Moves the Object smoothly"; `setRotation(vector)` and `setRotationSmooth(vector, collide, fast)` do the same for rotation. `isSmoothMoving()` reports a smooth move started by the two smooth functions, and `getPositionSmooth()` / `getRotationSmooth()` return the current target or `nil`. `getPosition()` / `getRotation()` return the current transform. | [Object: transform functions](https://api.tabletopsimulator.com/object/#setpositionsmooth), API docs @82e567b | unstated / stable | documented only | P10 |
| OBJ-13 | **Movement timing is undocumented.** No duration, easing, per-frame callback or completion callback is described for `setPositionSmooth` / `setRotationSmooth`; `collide` and `fast` are one-line flags and the return value is only typed boolean. A caller cannot know from the docs when a smooth move has finished except by polling `isSmoothMoving`. | as OBJ-12 | unstated / stable | documented only (absence); unverified (timing) | P10 times a smooth move and a retarget |

### Object events and player identity (EVT)

"Universal" handlers may be defined in the Global script and/or an Object
script; "Global" handlers only in the Global script; Object handlers only in an
Object script ([Events](https://api.tabletopsimulator.com/events/#event-handlers)).

| ID | Finding | Source | Version / branch | Label | Probe |
| --- | --- | --- | --- | --- | --- |
| EVT-1 | `onObjectPickUp(player_color, object)` is Universal and "Called whenever a Player picks up an Object". `player_color` is the colour string of the player. No return value is documented, so it cannot cancel the pick-up. | [Events: onObjectPickUp](https://api.tabletopsimulator.com/events/#onobjectpickup), API docs @82e567b | unstated / stable | documented only | P10 |
| EVT-2 | `onObjectDrop(player_color, object)` is Universal and "Called when an object is dropped by a player". No return value is documented, so a drop cannot be cancelled from this callback. | [Events: onObjectDrop](https://api.tabletopsimulator.com/events/#onobjectdrop), API docs @82e567b | unstated / stable | documented only | P10 |
| EVT-3 | `onObjectSpawn(object)` is Universal and "Called when an object is spawned/created". It has no player parameter. The docs do not say whether copies, state changes, `spawnObject*` calls or objects created while a save loads trigger it. | [Events: onObjectSpawn](https://api.tabletopsimulator.com/events/#onobjectspawn), API docs @82e567b | unstated / stable | documented only (signature); unverified (which creations fire it) | P10 counts spawn events for spawn, copy, paste, state change and load |
| EVT-4 | `onObjectDestroy(object)` is Universal and fires "whenever an object is about to be destroyed", "immediately before the Object's `onDestroy()`". The Object reference is valid in the callback but "won't be valid next frame". No player parameter. | [Events: onObjectDestroy](https://api.tabletopsimulator.com/events/#onobjectdestroy), API docs @82e567b | unstated / stable | documented only | P10 |
| EVT-5 | `onObjectEnterZone(zone, object)` and `onObjectLeaveZone(zone, object)` are Universal, take the zone and the object, and have no player parameter. Objects with tags "will only enter zones with compatible tags". `onObjectEnterScriptingZone` / `onObjectLeaveScriptingZone` are deprecated in favour of these. | [Events: onObjectEnterZone](https://api.tabletopsimulator.com/events/#onobjectenterzone), [Events: onObjectLeaveZone](https://api.tabletopsimulator.com/events/#onobjectleavezone), API docs @82e567b | unstated / stable | documented only | P10 |
| EVT-6 | `onObjectEnterContainer(container, object)` and `onObjectLeaveContainer(container, object)` are Universal; entry "Includes decks". No player parameter and no return value, so these callbacks cannot block container entry. | [Events: onObjectEnterContainer](https://api.tabletopsimulator.com/events/#onobjectentercontainer), [Events: onObjectLeaveContainer](https://api.tabletopsimulator.com/events/#onobjectleavecontainer), API docs @82e567b | unstated / stable | documented only | P10 |
| EVT-7 | `onObjectRotate(object, spin, flip, player_color, old_spin, old_flip)` is Universal. It is "Only called in response to explicit player rotation actions. Will _not_ be called when physics/collisions cause an object to rotate." Scripted rotation is not mentioned either way. Spin and flip are degrees in \[0, 360). | [Events: onObjectRotate](https://api.tabletopsimulator.com/events/#onobjectrotate), API docs @82e567b | unstated / stable | documented only (physics excluded); unverified (scripted rotation) | P10 calls `setRotation` and `setRotationSmooth` and watches for the event |
| EVT-8 | `onObjectFlick(object, player_color, impulse)` is Universal; `impulse` is the applied impulse as a Vector. No return value is documented, so a flick cannot be cancelled. | [Events: onObjectFlick](https://api.tabletopsimulator.com/events/#onobjectflick), API docs @82e567b | unstated / stable | documented only | P10 |
| EVT-9 | `onObjectStateChange(object, old_state_guid)` is Universal; `object` is the new object and `old_state_guid` is "The GUID of previous state/Object". Combines with OBJ-7: the event is the only documented signal that an entity's GUID changed underneath a mapping. | [Events: onObjectStateChange](https://api.tabletopsimulator.com/events/#onobjectstatechange), API docs @82e567b | unstated / stable | documented only | P10 |
| EVT-10 | `onPlayerAction(player, action, targets)` is Universal and returns a boolean: "Return `false` to prevent the action's default behavior." `player` is a Player instance (so `.color` and `.steam_id` are available), `action` is a `Player.Action` integer and `targets` a list of objects. The documented actions are Copy, Cut, Delete, FlipIncrementalLeft, FlipIncrementalRight, FlipOver, Group, Paste, PickUp, Randomize, RotateIncrementalLeft, RotateIncrementalRight, RotateOver, Select and Under. **There is no drop action in that list.** | [Events: onPlayerAction](https://api.tabletopsimulator.com/events/#onplayeraction), API docs @82e567b | unstated / stable | documented only (actions, cancellation); unverified (script-initiated actions) | P10 checks which actions reach it, including scripted pick-up and a drop |
| EVT-11 | `tryObjectEnterContainer(container, object)` is Global-only; "Return `false` to prevent the object entering". It receives no player, so a veto cannot depend on who moved the object. `filterObjectEnterContainer` is its deprecated name. | [Events: tryObjectEnterContainer](https://api.tabletopsimulator.com/events/#tryobjectentercontainer), API docs @82e567b | unstated / stable | documented only | P10 |
| EVT-12 | The other Global-only "try" handlers each receive `player_color` and cancel by returning `false`: `tryObjectRotate(object, spin, flip, player_color, old_spin, old_flip)`, `tryObjectRandomize(object, player_color)` and `tryObjectStateChange(object, new_state_index, player_color)`. | [Events: tryObjectRotate](https://api.tabletopsimulator.com/events/#tryobjectrotate), [Events: tryObjectRandomize](https://api.tabletopsimulator.com/events/#tryobjectrandomize), [Events: tryObjectStateChange](https://api.tabletopsimulator.com/events/#tryobjectstatechange), API docs @82e567b | unstated / stable | documented only | P10 |
| EVT-13 | **Object-level duplicates exist and are script-scoped:** `onPickUp(player_color)`, `onDrop(player_color)`, `onRotate(spin, flip, player_color, old_spin, old_flip)`, `onDestroy()`, `onStateChange(old_state_guid)` plus `tryObjectEnter(object)`, `tryRotate(...)`, `tryRandomize(player_color)` and `tryStateChange(new_state_index, player_color)`. They can only be defined in an Object script; an Object handler defined in the Global script "simply won't be called", and a Global handler defined in an Object script "simply won't be called" either. | [Events: Object Event Handlers](https://api.tabletopsimulator.com/events/#object-event-handlers), API docs @82e567b | unstated / stable | documented only | P10 installs one object script and one Global handler to confirm which fire |
| EVT-14 | **Several handlers may run for one event, and a veto stops the rest.** "Typically, if there are multiple event handlers for the one event ... then _all_ of these event handlers will be executed", but "If you return a value that triggers an optional side effect, then subsequent event handlers (for the same event occurrence) will _not_ be executed." A mapping handler may therefore never see an event another script cancelled. | [Events: Event Handler Execution](https://api.tabletopsimulator.com/events/#event-handler-execution), API docs @82e567b | unstated / stable | documented only | P10 with a second script that returns `false` |
| EVT-15 | **Do object events fire for scripted moves? The docs do not say.** The player-driven callbacks are described as player actions ("Called when an object is dropped by a player", "Called whenever a Player picks up an Object", "Called when a player rotates an object"), the spawn, destroy, zone and container callbacks name no cause at all, and only the rotate events explicitly scope themselves ("Only called in response to explicit player rotation actions. Will _not_ be called when physics/collisions cause an object to rotate"). Scripted movement appears in neither the included nor the excluded case, so `setPosition`, `setPositionSmooth`, `takeObject` and similar calls must be assumed indistinguishable from human moves until P10 runs. | Events pages @82e567b (onObjectPickUp, onObjectDrop, onObjectRotate, onObjectEnterZone, onObjectEnterContainer); no statement about scripts found in API docs or KB | unstated / stable | unverified | P10 |
| EVT-16 | **The player value for a non-player action is not documented.** `player_color` is typed as a colour string with no `nil` or empty-string case described, so it is unknown what a scripted (playerless) event would pass. | Events pages @82e567b | unstated / stable | unverified | P10 logs the exact argument for scripted moves |
| EVT-17 | **There is no position-change event.** The event list has pick-up, drop, flick, rotate, zone enter/leave, container enter/leave, spawn, destroy and state change, but no `onObjectMove` or equivalent. Unless EVT-15 shows events fire for scripted moves, a position change is only observable by polling `getPosition`, and a human drag only as a pick-up/drop pair. | [Events: Event Summary](https://api.tabletopsimulator.com/events/#event-summary), API docs @82e567b | unstated / stable | documented only (by omission); unverified (consequences) | P10 |
| EVT-18 | **Event delivery in multiplayer is not documented.** No page states whether a handler runs once host-side or once per connected client, nor whether a cancelled action propagates. A proposal recorded in a handler could therefore be recorded twice. | No statement found in API docs @82e567b or KB @709608e | unstated / stable | unverified | P10 (two clients, M4 conditions) |

**Consequences for #7:** GUID is the only documented object identity, so the
board map stores GUID strings and resolves them through `getObjectFromGUID` on
use, handling `nil`. It must re-key after a state change (OBJ-7) and cannot
assume GUIDs survive load or copy (OBJ-5, OBJ-6). Because the docs never say
whether events fire for scripted moves (EVT-15) or what player they carry
(EVT-16), every scripted move needs an explicit suppression guard until P10; a
human move is then a proposal carrying a GUID and a colour (OBJ-9). A drop
cannot be cancelled (EVT-2, EVT-10), so cancellation is a guard only, never the
reconciliation mechanism. `interactable = false` is the documented way to keep
players off an object during animation (OBJ-10); `locked` semantics are
unstated (OBJ-11).

