# MeepleMesh desktop bug report

Desktop testing covered the Global tic-tac-toe installation and the generic controller on a local copy of Root + Expansions (ENG/ITA). The first run used MeepleMesh 1.2.0 and a local 1.2.1-dev build on Windows with Tabletop Simulator v20.0.2 Public Beta 2. The follow-up used the published MeepleMesh 1.6.0 bundle on v20.0.5 Public Beta 8. Model replies in successful desktop tic-tac-toe tests came from a scripted loopback endpoint.

## Findings on v1.6.0

### Connection failure still leaves AI seats marked ready

**Repro.** In tic-tac-toe, configure Red as AI, enter a model name, and run **Test connection** while the Tabletop Simulator network approval is pending. Leave it pending until the test times out.

**Observed.** The panel reported a 60-second timeout and suggested increasing the timeout. The same panel showed **AI seats: ready** and prompted the host to press **Start AI**. The pending-request hint had correctly named the address earlier, but the final timeout message gave no guidance about the approval.

**Expected.** Make clear when the seat configuration is valid but connectivity is unverified or failed. If Tabletop Simulator cannot expose the approval state, the timeout message can direct the user to check the shield before increasing the timeout. Related to [#57](https://github.com/AndyW98/meeplemesh/issues/57) and [#58](https://github.com/AndyW98/meeplemesh/issues/58).

### An O pawn tips over without player input

**Repro.** Deploy the v1.6.0 Global bundle to an empty single-player table, let the board settle, and inspect the O home row. Press **New game** and inspect it again.

**Observed.** A pawn tipped over at its home position on initial load. A pawn tipped over again after reset. The board and X cubes remained in place. The exact physics cause was not isolated.

**Expected.** Pawns stay upright and in their home slots after spawning and reset. Check pawn size, home-slot spacing, and reset placement on a live TTS table.

### Root still shows successive Connector permission prompts

**Repro.** Load a fresh local copy of Root configured to use the Connector. Leave the first loopback permission request pending and observe the next destinations.

**Observed.** The v1.6.0 controller prompted for ports 47326, 47327, 47328, and 47329 over time. On this PC the Connector also failed to bind all four default ports. The port conflict has not been diagnosed. Red reached **AI thinking** in the Generic game window and completed zero actions.

**Expected.** A pending request should not cause a cascade of distinct permission prompts. Diagnose with a healthy Connector on the first port before deciding whether this is a regression in [#86](https://github.com/AndyW98/meeplemesh/issues/86) or behavior specific to an unavailable Connector. Verify the wait message from [#87](https://github.com/AndyW98/meeplemesh/issues/87) during the same run.

## Earlier desktop findings and retest status

| Finding | Observed on the earlier build | v1.6.0 retest |
| --- | --- | --- |
| Host panel ignores clicks | v1.2.0 showed the tooltip but ignored clicks because the host check rejected TTS player userdata. Applying [the userdata fix](https://github.com/AndyW98/meeplemesh/commit/f207330a73984188f804ac16d55f406c27718669) restored the panel in 1.2.1-dev. | The launcher opened the host UI in both tic-tac-toe and Root. |
| Seat buttons show the wrong assignment ([#56](https://github.com/AndyW98/meeplemesh/issues/56)) | In 1.2.1-dev, buttons still said **Empty** while the status indicated **AI** and both AI seats played. | Red's button correctly cycled **Empty → Human → AI**. All assignments across save/reload were not retested. |
| Retry appears to do nothing after reload ([#57](https://github.com/AndyW98/meeplemesh/issues/57)) | **Retry AI move** cleared the saved error, but the game remained paused until **Start AI** was pressed. | The pre-start instructions improved. Retry after a saved AI error was not retested on this version. |
| Permission prompt looks like a hung test ([#58](https://github.com/AndyW98/meeplemesh/issues/58)) | The UI continued to say **Testing connection…** while TTS waited in its separate Network access panel. | The active test now points to the shield icon and identifies the pending host and port. The timeout path still loses that context. |
| Panel readability | Small, translucent controls and tall rows partly cut off the Red row. The launcher blended into the upper-right player UI. | The centered launcher and more compact host panel worked at the tested window size. On Root, the expanded Generic game window overlapped the permission panel, but **Hide** collapsed it to the title bar and made the permission panel accessible. |

## Mocked stress findings

### Generic harness schedules two incompatible scenarios in one round

**Repro.** Run the v1.6.0 generic harness using Lua 5.2 from the repository root.

```sh
lua5.2 tests/harness/run_generic.lua --seed 2 --rounds 10 --mistakes 0 --object-every 2 --save-load-at 4
```

**Observed.** Round 4 reports **no objectable Red move**. In `tests/harness/generic.lua`, the objection scenario selects the Red move plan, then the reload scenario overwrites it with the question plan. The objection assertion still runs. Moving the reload to round 5 passed for this seed at both 0% and 15% injected errors.

**Expected.** Reject overlapping scenario schedules with a clear error or explicitly handle the combined scenario. Keep the independent objection and reload checks.

### High fault rates expose a turn recovery gap in the harness

With objection rounds and reload rounds separated, five of 150 generic-mode rounds ended with Blue still holding the turn instead of returning to White. All five occurred in the 70% injected-error cases. One repro is seed 1, 10 rounds, objections every two rounds, reload at round 5, and 70% errors. Round 7 ends on Blue.

The harness performs one recovery sequence per round. An AI that receives the turn after that sequence may also need host intervention. This result does not establish a product deadlock. Retest with explicit host recovery for each blocked seat and confirm whether **Retry** and **Next seat** remain usable.

### Long in-process test batches can exhaust mock file handles

The final generic configuration in a combined batch of 30 harness configurations failed with **Too many open files** at `tests/stubs/tts.lua`, where the mock constructs Lua userdata using `io.tmpfile()`. The same scenario reached its gameplay assertions in a fresh Lua process. This was observed with multiple embedded Lua 5.2 runtimes sharing one Python process. Lifecycle behavior in the standard one-process-per-harness CLI was not assessed.

## Successful checks and remaining coverage

- **Tic-tac-toe live in TTS, 1.2.1-dev.** A scripted loopback endpoint passed **Test connection**, Red placed a pawn, a midgame save restored the board with AI paused, and an AI-vs-AI match finished in seven moves with White winning. The standalone Connector answered its local status endpoint.
- **Tic-tac-toe mocked, 1.6.0.** All 180 games across 15 seed and fault settings completed. The harness repeated each configuration and checked results against the replay.
- **Generic mode mocked, 1.6.0.** The non-overlapping matrix ran 150 rounds, reverted 75 objections, and detected no leaks in its synthetic privacy checks. The five turn-recovery failures are detailed above.
- **Root live in TTS, 1.6.0.** The controller-only update preserved Root's Global Lua and UI. Root setup progressed through language, deck, two factions, and the Autumn map. **Find buttons** discovered 64 controls during faction selection. **Next seat** handed control from White to Red AI. The **MeepleMesh Root v1.6 Autumn checkpoint** restored the map and Red's turn with AI paused.
- **Open live checks.** Human drag-and-drop was inconclusive. Live-model moves, AI button presses and objections on Root, Root's live hidden-information checks, and full Root rounds remain unverified. No rulebook was provided for the Root test.
- **Tooling.** The earlier targeted deploy and bundle suites passed 48 checks with four Lua-dependent skips. The broader Windows tooling run failed in release and repository-hygiene checks. Those failures were not isolated as MeepleMesh regressions.
