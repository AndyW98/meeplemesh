# Building, testing and deploying

How to build the MeepleMesh Tabletop Simulator (TTS) scripts, run the checks,
and push a build into a local development save. Issue #2; the TTS facts used
here come from the [TTS API audit](tts-api-audit.md) (decisions D1 to D5, D17).

**What is verified:** every command on this page was run on Linux (Ubuntu
24.04, Lua 5.2.4, busted 2.2.0, luacheck 1.1.2, LuaCov 0.17.0, Python 3.13)
without TTS. **Nothing on this page has been run inside TTS yet.** Unit tests
are **mocked** (TTS API stubs, fake editor server). See
[Mocked vs verified](#mocked-vs-verified).

## Quick start

```sh
scripts/install-tools.sh   # once: lua5.2, busted, luacheck, luacov(-html); --check only reports
make check                 # forbidden files + lint + tests + harness + build
make coverage              # HTML coverage report
make build VERSION=1.2.3 CHANNEL=stable
make deploy                # push into the LOCAL dev save loaded in TTS
```

| Command | Does | Output |
| --- | --- | --- |
| `make build` | Bundles `mod/*.lua` and their modules, stamps version/channel, reports size | `build/mod/global.lua`, `build/mod/global.xml`, `build/mod/controller.lua`, `build/mod/manifest.json` |
| `make lint` | luacheck with TTS globals (undefined globals fail), `bash -n` on scripts | console |
| `make test` | busted specs on Lua 5.2 + Python tooling tests | `build/reports/tests/lua-junit.xml`, `build/reports/tests/tools-junit.xml` |
| `make harness` | Headless tic-tac-toe AI vs AI games through `mod/global.lua` (mocked TTS, scripted seeded model), run twice for determinism ([adapters](adapters.md#tests)) | console |
| `make coverage` | busted with LuaCov, HTML reporter | `build/reports/coverage/index.html` |
| `make forbidden` | Fails if saves, keys, caches, build output or PDFs are tracked | console |
| `make check` | `forbidden`, `lint`, `test`, `harness`, `build` | all of the above |
| `make deploy` / `make deploy-dry-run` | Editor-API deploy to a local dev save | console |
| `make release VERSION=x.y.z` | Release assets (calls `scripts/build-release.sh`) | `dist/` |
| `make tools-check` | Reports which tools are installed | console |
| `make clean` | Removes `build/`, `dist/`, coverage stats | |

Requirements: `python3` (3.8+, standard library only), `lua5.2`, `luac5.2`,
`busted`, `luacheck`, `luacov` (its built-in HTML reporter), and Go 1.24.1+
for the MeepleMesh Connector (`make test-connector`, part of `make test`;
see [connector.md](connector.md); install Go yourself, CI uses
`actions/setup-go`). `scripts/install-tools.sh` installs the others with apt and luarocks (pinned rock versions inside the script)
and is idempotent; CI (#32) calls it. In this container it was only run with
`--check`; the install path is untested here (no network).

## Layout

```
sdk/                 game-independent SDK (Lua 5.2); README per module says what it owns
  version.lua        installed version/channel (from the build), semver compare
  state/ agents/ providers/ ui/ board/ security/ sandbox/ updates/ connector/
  host/              the host core shared by the Global script and the controller object (#66)
adapters/            game-specific adapters (none yet); sdk/ never requires them
mod/global.lua       entry script for the TTS Global target (games built for MeepleMesh)
mod/global.xml       the host panel (pasted Global UI; embedded in the controller bundle)
mod/controller.lua   entry script for the MeepleMesh controller object (existing mods, #66)
tools/build/         bundle.py, package_release.py, INSTALL.md.in
tools/deploy/        tts_deploy.py (editor API, loopback only)
tools/probes/        TTS runtime probes from #1 (not bundled, not linted)
tests/spec/          busted specs (*_spec.lua)
tests/stubs/         labelled TTS API mocks (require("tts"))
tests/tools/         Python unittest tests for the tooling + run.py (JUnit)
scripts/             install-tools.sh, build-release.sh, check-forbidden-files.sh
```

`sdk/` must stay game-independent: the bundler refuses an `sdk/` module that
requires `adapters.*`, and `tests/tools/test_repo_hygiene.py` fails if SDK
code mentions an adapter or a flagship game.

### Adding a module

1. Create `sdk/<area>/<name>.lua` returning a table. Use only the Lua 5.2
   subset TTS loads (no `io`, `load`, `os.getenv`, `debug`; no lambda syntax;
   audit LUA-2..LUA-5, LUA-10). Do not define globals.
2. Load it elsewhere with a **string literal**: `local m = require("sdk.<area>.<name>")`.
   `require(variable)` fails the build. `pcall(require, "x.y")` marks an optional
   module that is bundled only if it exists.
3. Add `tests/spec/<area>/<name>_spec.lua`. Use `require("tts").install()` for
   TTS globals; extend `tests/stubs/tts.lua` when you need another one.
4. `make check` and `make coverage`.

A new TTS target (for example an object script) is a new `mod/<target>.lua`;
the build emits `build/mod/<target>.lua` automatically. The deploy tool only
handles the Global target today.

### Two hosts, one core (#66)

`sdk/host/runtime.lua` is the host core (panel, connection, seats, agent
queue loop, persistence). Two entry scripts run it:

| Target | For | Game mode | Panel |
| --- | --- | --- | --- |
| `global` (`mod/global.lua`) | Games built for MeepleMesh (tic-tac-toe) | tic-tac-toe, defined in the entry | `mod/global.xml`, pasted as the Global UI |
| `controller` (`mod/controller.lua`) | An existing mod with its own Global script | `generic` (`sdk/host/generic_mode.lua`, sandbox adapter, no adapters bundled) | Built at run time from the embedded `mod/global.xml`: merged into the mod's Global UI, or on the controller object (`sdk/ui/target.lua`; both UNVERIFIED until probe P12) |

The controller has no `mod/controller.xml` on purpose: nothing may be pasted
into an existing mod's Global UI. Instead the bundler generates the module
`sdk.build_ui` (`{ global = "<text of mod/global.xml>" }`, one key per
`mod/<target>.xml`) into every bundle that requires it, and the controller
parses it with `sdk/ui/xml.lua`. `make deploy` pushes only the Global script;
`make deploy-controller` pushes `build/mod/controller.lua` into the controller
object of a LOCAL save once that block has a placeholder script (see
[Deploying the controller](#deploying-the-controller-to-a-block)), or paste it by hand
([Add MeepleMesh to an existing mod](../user-guide/add-to-existing-mod.md)).
No saved-object JSON is generated: the saved-object file format is not in
the audit, so the release ships paste instructions instead.

## Bundling

TTS has no runtime `require`, `load` or `io` (audit LUA-2..LUA-4, D1), so
`tools/build/bundle.py` combines the modules at build time:

1. Every `mod/*.lua` is an entry; `require("...")` calls with string literals
   are found with a small Lua tokenizer (strings and comments are skipped) and
   resolved to `sdk/...` or `adapters/...` files, recursively.
2. The bundle starts with a header line (`-- MeepleMesh <version> (<channel>): ...`),
   a ~20-line prelude defining a **local** `require` over a module table, then
   each module wrapped as `__mm_modules["name"] = function(...) <source> end`
   in sorted order, then the entry script. Modules load lazily, once; circular
   requires raise an error.
3. Each bundle is compile-checked with `luac5.2 -p` (`--syntax-check auto|on|off`;
   release builds use `on`).
4. `manifest.json` records version, channel and, per target, bytes, SHA-256
   and module list. The build prints the size because no script size limit is
   documented (audit LUA-9, D3).

**Why Python:** CI runners have it preinstalled; the standard library covers
tokenising, hashing, deterministic ZIPs and sockets for deploy, so one language
serves bundle, release and deploy with no extra dependencies. A Lua bundler
(for example luabundle, which the official Atom plugin uses, LUA-12) would add
a rock and still need a separate packager.

**Reproducibility:** no timestamps, absolute paths, host names or random order
go into the output; line endings are normalised to LF; modules are sorted.
Release ZIPs use stored (uncompressed) entries with fixed dates and modes, so
their bytes do not depend on the zlib version. Tests:
`ReproducibilityTest` in `tests/tools/test_bundle.py` (two builds byte-identical,
also from another working directory) and `test_release_is_reproducible` in
`tests/tools/test_release.py`.

Error line numbers reported by TTS refer to the bundle; each module is preceded
by a `-- module <name> (<path>)` comment to map them back.

## Version stamping

The version and channel are build inputs, never source edits:

```sh
python3 tools/build/bundle.py --version 1.2.3 --channel stable   # or: make build VERSION=1.2.3 CHANNEL=stable
```

The bundler generates the module `sdk.build_info` (`{ version = ..., channel = ... }`);
`sdk/version.lua` reads it via `pcall(require, "sdk.build_info")`. Unbundled
(unit tests) the module is absent and the SDK reports `0.0.0-dev` / `dev`.
Rules: versions are SemVer 2.0.0 without `v`; channels are `dev`, `beta`,
`stable`; `stable` refuses prereleases and `dev` requires one. A test checks
that `sdk/build_info.lua` is never committed.

### Release assets (for #32)

```sh
scripts/build-release.sh <version> [channel]   # channel defaults to stable, or beta for prereleases
```

semantic-release's exec plugin calls this with `${nextRelease.version}`. It
writes:

| File | |
| --- | --- |
| `dist/meeplemesh-<version>.zip` | `meeplemesh-<version>/global.lua`, `global.xml`, `controller.lua`, `manifest.json`, `INSTALL.md` |
| `dist/meeplemesh-<version>-INSTALL.md` | Install notes (from `tools/build/INSTALL.md.in`) |
| `dist/SHA256SUMS.txt` | `sha256sum -c` compatible checksums of the two files above |

Only files listed in the manifest are packaged (their checksums are verified
first), so stray files in `build/` cannot leak into a release.

## Deploying to a local dev save

**Never deploy into a subscribed Workshop mod.** Load the mod or an empty
table, use Games > Save & Load > **Create** to make your own save (audit SP-7),
and load that save before deploying.

```sh
make deploy-dry-run   # fetch scripts and show what would change; sends messageID 0 only
make deploy           # build, then Save & Play the Global script
```

`tools/deploy/tts_deploy.py` (audit section 3, D4, D5):

- connects only to `127.0.0.1` or `::1` (`--host`); `localhost`, LAN
  addresses and `0.0.0.0` are refused before any socket opens. It listens for
  replies on the same loopback address, port 39998;
- sends messageID **0** (get scripts) and **1** (Save & Play) only. Any other
  ID, including **3 (Execute Lua Code)**, is refused in code and by tests;
- sends only the Global script (GUID `-1`), so other objects stay untouched
  (EE-7), and sends the current Global UI back unchanged because omitting
  `ui` would delete it (`--ui file.xml` replaces it);
- refuses to replace a non-empty Global script whose first line is not a
  MeepleMesh build header (the subscribed mod's own scripting, for example)
  unless `--allow-replace` is given;
- never prints script contents; prints TTS `print`/error messages that arrive
  after the reload;
- reminds you to **save in TTS** afterwards: whether Save & Play writes the
  save file on disk is unverified (SP-10).

Only one program can listen on port 39998: close Atom/VS Code TTS plugins
first. TTS's own port 39999 may accept connections from other machines
(EE-3, unverified); block it in your host firewall.

### Deploying the controller to a block

`make deploy-controller` (`tts_deploy.py --controller`) sends Save & Play for
the controller object only (Global untouched, messages 0 and 1 only, never 3).
TTS's Save & Play ignores an object that has **no script** (EE-12, observed by
the owner, issue #92), so a brand-new block must be primed once:

1. Spawn a block in your local save, right-click it > **Scripting** >
   **Scripting Editor**, type the single line `-- MeepleMesh controller`,
   click **Save & Play**.
2. `make deploy-controller` (with several candidates:
   `make deploy-controller OBJECT_GUID=<guid>`). The tool finds the one object
   whose script starts with `-- MeepleMesh`, keeps its UI, and refuses any
   object whose script is not ours unless `--allow-replace`.

If the block is not listed, the tool sends nothing and prints these steps.
Status: mocked (fake server); not run against real TTS.

### Manual paste fallback

If the editor API does not work for you (or you prefer not to use it):

1. `make build` (or unzip a release).
2. In TTS, load your **local** dev save; open the scripting editor
   (top bar **Scripting**, or **Modding** > Scripting in newer builds) and
   select the **Global** tab.
3. Select all, paste the contents of `build/mod/global.lua`, click **Save & Play**.
4. Host chat should show `[MeepleMesh] MeepleMesh 0.0.0-dev (dev) loaded`.
5. Save the game (Games > Save & Load > Save).

## Lint

`.luacheckrc` defines three standards: `moonsharp_tts` (the Lua 5.2 library
subset TTS documents, LUA-2, with `os` limited to `clock/date/difftime/time`
and `io`, `load*`, `dofile`, `debug`, `package` absent), `tts_api` (TTS global
functions and classes, read-only) and `tts_events` (event handlers such as
`onLoad`, writable only in `mod/`). Any other global read or write is a
warning and fails `make lint`. Tests use `lua52+busted`. `tools/probes/` is
excluded.

## Reports

| Report | Path | Format |
| --- | --- | --- |
| Lua unit tests | `build/reports/tests/lua-junit.xml` | JUnit XML (busted `-o junit`) |
| Tooling tests | `build/reports/tests/tools-junit.xml` | JUnit XML (`tests/tools/run.py`) |
| Coverage | `build/reports/coverage/index.html` | LuaCov built-in HTML reporter, covers `sdk/`, `adapters/`, `mod/` |

#34 publishes these on Pages labelled as **mocked unit tests**. Both JUnit
files are written even when tests fail.

## Mocked vs verified

| Item | Status |
| --- | --- |
| Build, reproducibility, version stamp, release packaging | verified on Linux (tests + commands below) |
| Bundle loads on reference Lua 5.2 without `require`/`load`/`package`, prints the stamped version | mocked (stubbed `print`, reference Lua, not MoonSharp) |
| Bundle runs in TTS (MoonSharp) | **not run** (needs owner; audit M6) |
| Deploy protocol (messages 0/1, loopback, UI kept, guard) | mocked (fake local editor server) |
| Controller deploy and the fresh-block placeholder step (EE-12) | mocked; **not run** in TTS |
| Deploy against real TTS | **not run** (needs owner; audit P08, M7) |
| IPv6 (`::1`) deploy | test skipped here (no IPv6 loopback in this container) |
| `scripts/install-tools.sh` install path | only `--check` run here |

## Recorded output

Run on commit `9776f20` of `work/1-2-sdk-layout-build` (abridged where marked).

`make check`:

```text
scripts/check-forbidden-files.sh
check-forbidden-files: OK (50 tracked files checked)
luacheck .
Checking mod/global.lua                           OK
Checking sdk/version.lua                          OK
Checking tests/spec/global_spec.lua               OK
Checking tests/spec/version_spec.lua              OK
Checking tests/stubs/tts.lua                      OK

Total: 0 warnings / 0 errors in 5 files
bash -n: scripts/*.sh OK
busted (Lua 5.2, mocked TTS): <testsuites skip='0' failures='0' errors='0' tests='13' time='0.01'>
python3 tests/tools/run.py --junit build/reports/tests/tools-junit.xml
[... 69 test lines abridged ...]
Ran 69 tests in 7.096s

OK (skipped=1)
JUnit report: build/reports/tests/tools-junit.xml
python3 tools/build/bundle.py --version "0.0.0-dev" --channel "dev" --out build/mod
built global.lua       5615 bytes (5.5 KiB)  sha256 a6f4c2b9d21d7f2d  modules: sdk.build_info, sdk.version
bundle size: 5615 bytes total in 1 target(s); version 0.0.0-dev, channel dev -> build/mod
```

`make coverage` (HTML summary: 100% coverage, 65 hits, 0 missed;
`mod/global.lua` 3/3, `sdk/version.lua` 62/62):

```text
busted --lua=lua5.2 --coverage -o TAP > build/reports/coverage/busted.tap
luacov
coverage report: build/reports/coverage/index.html
```

`make release VERSION=1.2.3`, run twice; the second ZIP compared with `cmp`:

```text
scripts/build-release.sh "1.2.3"
built global.lua       5613 bytes (5.5 KiB)  sha256 56dc59752e228d5d  modules: sdk.build_info, sdk.version
bundle size: 5613 bytes total in 1 target(s); version 1.2.3, channel stable -> build/release/mod
packaged meeplemesh-1.2.3-INSTALL.md              2085 bytes
packaged meeplemesh-1.2.3.zip                     8552 bytes
wrote SHA256SUMS.txt:
ff8108347d1667d644d35446ee69ceca868e83ad79f6ec8d01ab3f140c4fbbe5  meeplemesh-1.2.3-INSTALL.md
aed94ddf808ce84b9e8aedbc226b2fcd295db9babd7a05c61c85eb50b169b0df  meeplemesh-1.2.3.zip
zip byte-identical across two builds
```
