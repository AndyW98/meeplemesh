# Update checks (#33)

MeepleMesh tells the host when a newer release exists. It only **reports**: it never downloads,
executes or replaces anything, and it opens no URLs (links are shown as copyable text; opening
URLs from TTS is unverified). Code: `sdk/updates/`. User-facing steps:
[Updating](../user-guide/updating.md).

## Installed version

`require("sdk.version")` gives `version()` and `channel()` (`dev`, `beta`, `stable`). They come from
the generated `sdk.build_info` module written by the build (`tools/build/bundle.py`); nothing is
hand-edited. Unbundled (unit tests) the defaults are `0.0.0-dev` / `dev`. The host panel shows
`version.describe()` as its about line.

## Sources

| Source | Status | Endpoint |
| --- | --- | --- |
| GitHub stable | implemented, mocked tests only | `GET https://api.github.com/repos/AndyW98/meeplemesh/releases/latest` |
| GitHub prereleases | implemented, mocked tests only | `GET https://api.github.com/repos/AndyW98/meeplemesh/releases?per_page=20` (only when `include_prereleases`, default on for `beta`/`dev` builds) |
| Steam Workshop | **off, unverified** | none; interface only (`sdk/updates/workshop.lua`) |

* No API key. Requests send `Accept` and `User-Agent` headers; whether TTS honours a custom
  `User-Agent` is unverified (audit WR-21) and GitHub's API expects one. If GitHub rejects the
  request the check reports "unavailable" and gameplay is unaffected.
* HTTP errors are not request errors in TTS (`is_error` is false, check `response_code`; WR-5), so
  the classifier reads `response_code`. HTTPS from TTS is documented only by example (WR-18).
* Versions are compared with `sdk.version.compare` (semver precedence; a release outranks its own
  prereleases). A prerelease is shown separately and never counted as the stable update. Drafts
  and tags that are not semver are ignored. Only `https://github.com/` links are kept.
* **Rate limits.** GitHub limits unauthenticated API calls; check the current figure in GitHub's
  REST API documentation (not restated here). The checker keeps a minimum interval per source
  (automatic: 6 h, "Check now": 60 s, both configurable), counts failed attempts toward the
  interval, caches the last good result and, on 403/429 with `X-RateLimit-Remaining: 0`,
  `X-RateLimit-Reset` or `Retry-After`, stops requesting until that time (default back-off 1 h if no
  header). A 403 without those headers is treated as an ordinary HTTP error.
  `request.getResponseHeader` is documented (WR-6) but its header-name case handling is unverified.
* **Steam Workshop.** `PUBLISHED_ITEM_ID` is empty, so no request is ever made. Even with an id,
  nothing is requested unless a fetcher is injected (`opts.workshop_fetch(item_id, callback)`),
  because no key-free metadata endpoint has been confirmed from a primary source or in a real
  WebRequest call. Fallback: Workshop checks stay off and the user guide points to the Workshop
  page. Results with a version are compared as semver; results with only an update timestamp are
  compared with the installed publication timestamp and labelled "detected by timestamp only".
  The same version found on both sources is shown once.
* Workshop publication stays manual and separate from GitHub releases (see
  [releasing](releasing.md)).

## Behaviour

* On load (`checker:on_load()`): skipped when opted out, when `config.enabled` is false, or on a
  `dev` build. "Check now" always works (except during a rate-limit back-off).
* Failures never raise: request starts, callbacks, subscribers and `on_done` are all behind
  `pcall`; tests cover malformed JSON, empty bodies, HTTP 4xx/5xx, offline (`is_error`), a
  `WebRequest` that throws, rate limits, and garbage saved state.
* `checker:dispose()` makes late responses harmless (call it when `onLoad` rebuilds, audit D15).
* Notice states (all text, non-blocking): update available (source, installed vs latest, link),
  prerelease, timestamp-only Workshop change, up to date, ahead of latest, no release yet,
  unavailable (offline / rate limit / error, with the last good result kept), checks off, dev build.
* Dismiss hides the current release only (a newer release shows again); snooze hides all notices
  for a day (configurable); opt-out is persisted.
* `checker:take_announcement()` returns a one-line chat message once per release for the host.

## Wiring

`mod/global.lua` and `mod/global.xml` follow these steps (wired in iteration 3; mocked specs in
`tests/spec/updates/global_wiring_spec.lua`). The host panel was raised to 870 px for the section,
and the announcement uses `print()`, which reaches the host only (audit UI-8). The panel layout
and the in-game check are **unverified** until the owner runs them.

1. **XML.** Paste `sdk/updates/section.xml` into the `mm_panel` `VerticalLayout` in
   `mod/global.xml` (for example below the header row). It uses existing classes and the shared
   `mmUiClick` / `mmUiEndEdit` handlers. Raise the panel height if needed.
2. **Create** in `onLoad` (after the host panel controller exists):

   ```lua
   local checker_mod = require("sdk.updates.checker")
   local panel_section = require("sdk.updates.panel_section")
   updates = checker_mod.new({ state = saved.updates })       -- saved.updates may be nil
   controller:add_section(panel_section.new({ checker = updates }))
   ```

3. **Start** the check, then announce to the host only (never `printToAll`):

   ```lua
   if updates:on_load() then
       updates:subscribe(function(c)
           local line = c:take_announcement()
           if line then printToColor(line, host_color) end
       end)
   end
   ```

4. **Save**: include `updates:export_state()` in the `onSave` table (plain strings, numbers and
   booleans; no secrets).
5. **Dispose**: call `updates:dispose()` on the old checker when `onLoad` runs again (rewind).
6. The section's `owns` matches the `mm_upd_` prefix and handlers only run for the host.

## Verification status

| Claim | Status |
| --- | --- |
| Version compare, throttling, cache, back-off, opt-out, dismiss/snooze, error handling, Workshop-off | unit tests (mocked WebRequest, fake clock, fake controller) |
| GitHub endpoints work from inside TTS (HTTPS, headers, `User-Agent`, header reads) | **unverified** until probe P04 and an in-game run |
| `InputField readOnly` in `section.xml` | **unverified** in game |
| Steam Workshop metadata without a key | **unverified; support not claimed** |
