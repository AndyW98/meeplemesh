# Iteration 4.1 bug tickets (draft, from the 2026-12-07 Root test in TTS)

**Filed as #85–#92 (iteration 4.1) and #93 (iteration 5).** Fixes: see the [iteration 4.1 checkpoint](../iterations/iteration-4.1-checkpoint.md).

Drafts to file as GitHub issues. Labels: `bug`, `iteration-4`, plus the area label shown.
Every ticket is game-agnostic: Root is only where the bug was seen.

---

## 1. MeepleMesh button can't be clicked in the top-right corner
**Labels:** bug, area: tts, iteration-4 · **Status:** fixed on `work/4.1-toggle-position` (61a350e), needs in-game re-check

**Seen:** The `mm_toggle` button at UpperRight (offsets -60 and -110) showed but no click reached the script. TTS's player list covers that corner and takes the clicks.
**Fix:** moved to UpperCenter `0 -110` (mod/global.xml), with a spec test and updated user-guide wording.

- [ ] Button opens the host panel in a real TTS session (Root save)
- [ ] Docs say "below the menu bar" everywhere

---

## 2. Connector probe times out while TTS's network-permission prompt is open
**Labels:** bug, area: sdk, area: tts, iteration-4

**Seen:** TTS asks the host to allow each destination (127.0.0.1:47326…47329). While the prompt waits, the request hangs; `Client:probe` (sdk/connector/client.lua) times out and moves to the next candidate port, so TTS asks again for 47327, 47328 and 47329. The host sees up to four prompts for one Connector.

- [ ] A pending permission prompt does not make the probe move on to another port (e.g. longer first timeout, or retry the same port before moving on)
- [ ] Only one prompt appears when the Connector is on the default port
- [ ] Unit test for the timeout/retry order; in-game check labelled

---

## 3. Setup guide says "The Connector is not running yet" while the permission prompt is open
**Labels:** bug, area: sdk, iteration-4

**Seen:** sdk/ui/connect_flow.lua shows `not_running` after a probe timeout, though the Connector was running and TTS was only waiting for the host to click Allow.

- [ ] A timeout is reported as "Waiting for Tabletop Simulator: allow the connection in the prompt" (or similar), not "not running"
- [ ] "Not running" is shown only for a refused connection / all ports failing after permission
- [ ] Spec test for each message

---

## 4. Generic game window's Hide keeps its full height
**Labels:** bug, area: sdk, area: tts, iteration-4

**Seen:** Pressing Hide in the Generic game window (sdk/ui/generic_section.lua) folds the content but the window keeps its full height, so it still covers the Permissions panel below it.

- [ ] Hidden window shrinks to its title bar
- [ ] Show restores the previous height
- [ ] Spec test; in-game check labelled

---

## 5. AI can't press a mod's button as its own seat colour
**Labels:** bug, area: sdk, iteration-4

**Seen:** Root's faction selectors check which colour clicked. MeepleMesh's `press` action (sdk/sandbox/execute.lua) calls `owner.call(click_function, {o, seat, false})`. `Object.call` passes one table, so the mod's `function(obj, color)` gets no colour and the AI's faction pick does nothing. Calling the function through `getVar` instead fails in MoonSharp ("Unexpected type in table ctor : false") **after running part of the mod's function**, which can leave the table half-changed. There is no supported TTS API to click a button as a given colour.

- [ ] `press` never uses the `getVar` cross-script route
- [ ] When a button may depend on the clicker's colour, the AI asks a person in chat to press it (naming the button, the object and the seat) instead of failing silently
- [ ] The AI's observation says which presses were handed to a person and whether they happened
- [ ] Docs: limitation explained in the user guide

---

## 6. AI can't tell buttons apart when their labels are empty
**Labels:** bug, area: sdk, iteration-4

**Seen:** sdk/sandbox/reader.lua puts only button labels in the observation. Root's faction selectors have empty labels, so the AI saw several identical blank buttons. Their click-function names (`aquile`, `marchesa`, `alleanza`…) and tooltips identify them.

- [ ] Observations include each button's tooltip and click-function name (within `max_text`), at least when the label is empty
- [ ] Privacy: nothing from hidden zones; spec tests

---

## 7. Save & Play (reload) loses the controller's settings
**Labels:** bug, area: sdk, area: tts, iteration-4

**Seen:** After a Save & Play reload of the Root save, the controller came back without its seat assignments, provider choice and model; the host had to set them up again.

- [ ] Confirm whether a normal save/load keeps the controller's onSave state (Save & Play vs. load from file)
- [ ] Settings (never keys) survive a reload, or the panel says clearly that they were reset
- [ ] Test evidence labelled mocked vs in-game

---

## 8. Dev tooling: editor deploy can't add a script to an object that has none
**Labels:** bug, type: infra, iteration-4

**Seen:** TTS's external editor API (Save & Play, messageID 1) ignores objects that have no script yet, so the controller couldn't be deployed to a new block; the save JSON had to be edited by hand.

- [ ] Deploy tool or docs (docs/user-guide/add-to-existing-mod.md) cover adding the controller to a fresh object
- [ ] Never uses Execute Lua (messageID 3)

---

## 9. Feature (related): the AI reads table chat and can talk
**Labels:** enhancement, type: feature, area: sdk (overlaps #18 diplomacy, iteration 5)

**Idea from the playtest:** players should be able to talk to the AI and give instructions.

- [ ] Recent public chat is part of the AI's observation (bounded, redacted)
- [ ] `@Red …` messages reach that seat's AI as instructions or hints
- [ ] A `say` action posts the AI's message to chat
- [ ] Needed by ticket 5 (asking a person to press a button)
