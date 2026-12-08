# Getting started

This page takes you from nothing to an AI opponent in Tabletop Simulator (TTS), in order. Each
step links to the detailed page for that topic.

!!! warning "Status: not yet played in TTS"
    Everything here is built and tested outside TTS against mocked TTS APIs and scripted test
    models. **Nothing has been checked in a real TTS game yet.** The owner's first in-game run
    follows the [iteration 3 in-game test plan](../testing/iteration-3-in-game.md). If something
    here does not match what you see, please
    [open an issue](https://github.com/AndyW98/meeplemesh/issues).

## What you need

- **Tabletop Simulator** on the computer that hosts the game. Only the host needs MeepleMesh;
  other players just join.
- **A model**, either of these:
    - **A local model server** on the host computer, such as Ollama, LM Studio or the llama.cpp
      server. No account or key is needed.
    - **A cloud provider account and API key**, used through the **MeepleMesh Connector**. The
      Connector is a small app that keeps your key out of TTS.
- **A MeepleMesh release** from the
  [Releases page](https://github.com/AndyW98/meeplemesh/releases/latest). Download the mod ZIP,
  `SHA256SUMS.txt` and, for cloud models, the Connector archive for your system.

This page uses **tic-tac-toe**, an optional reference game built for MeepleMesh that proves the whole loop.
To give an AI a seat at an **existing** TTS game without an adapter, use the controller object instead:
[Add MeepleMesh to an existing mod](add-to-existing-mod.md). That generic mode (seats, whose turn, physical
moves, questions, objections) is built and tested outside TTS, but **not yet checked in TTS**.

## 1. Install the mod

The short version is below; the full steps are on [Install](install.md).

1. Check the download against `SHA256SUMS.txt`.
2. In TTS, create a **new local save** (Games > Save & Load > Create) and load it. Never install
   into a subscribed Workshop mod, and never upload the result.
3. Open the scripting editor, select the **Global** tab, and replace its contents with `global.lua`
   from the ZIP.
4. Replace the Global **UI** (XML) with `global.xml` from the ZIP.
5. Click **Save & Play**, then save the game.

If it worked, host chat shows `[MeepleMesh] MeepleMesh <version> (stable) loaded`. A
**MeepleMesh** button also appears at the top centre, below the menu bar, and only the host can see it.

## 2. Connect a model

Click **MeepleMesh** (top centre, below the menu bar) to open the host settings panel. In **Connect a model**, choose a
**Connection** mode. Each mode has its own detailed page.

=== "Local model (no key)"

    1. Start your model server on the host computer, for example `ollama serve`.
    2. Set **Connection** to *Local model on this computer*, then click **Server** to pick your
       server. Its usual address is filled in.
    3. Type the **Model** name your server uses, for example the name shown by `ollama list`.
    4. Click **Test connection**. It should say *Connected to &lt;model&gt; in &lt;n&gt; ms*.

    Details: [Host setup](host-setup.md#connect-a-model).

=== "Cloud model (via the Connector)"

    1. The **Connect a model** guide opens the first time you open the panel. Later, open it with
       **Setup guide** next to the Connection button. Choose **Cloud provider (uses MeepleMesh
       Connector)**.
    2. Download the Connector for your system from the release page the guide shows, then open it.
       It is unsigned, so Windows and macOS will warn you the first time; the detailed page shows
       how to get past that. Keep its window open while you play.
    3. On the Connector's page in your browser, choose your provider, paste your API key and
       click **Save**.
    4. Back in TTS, the guide finds the Connector within a few seconds and says **Connected**.
       Pick a model if you want, click **Test connection**, then **Done**.

    Your key stays in the Connector. TTS only talks to it on your own computer (`127.0.0.1`), and
    the key is never saved in the game.

    Details: [Connect a cloud model](connect-cloud-model.md).

!!! note "Local connections are unverified"
    Both modes rely on TTS reaching a server on your own computer over plain `http`. This has not
    been checked in TTS yet (probe P04 in the test plan). If **Test connection** fails with
    `network` even though the server is running, report it. It is the first thing the in-game
    test checks.

## 3. Choose who plays

In the panel's **Seats** list, click a seat's button to switch it between **Human**, **AI** and
**Empty**. For tic-tac-toe, **White plays X** and moves first, and **Red plays O**.

- **You against the AI:** sit at White and leave it *Human*; set Red to *AI*.
- **AI against AI:** set both seats to *AI* and sit somewhere else, or just watch.

Each AI seat can use its own model and timeout. Leave those fields empty to use the connection's
defaults. More: [Host setup → Assign seats](host-setup.md#assign-seats).

## 4. Play

1. In the panel's **Tic-tac-toe** section, press **Start AI**. The AI never acts before you do,
   including after loading a save.
2. On your turn, drop one of your pieces on an empty cell.
3. The AI answers by moving one of its pieces. The panel shows whose turn it is and the result.
4. **New game** clears the board.

If you make a move that breaks the rules, it waits under **Disputed moves**, where you choose
**Accept** or **Revert**. If the AI gets stuck, the panel says what to do next, usually **Retry AI
move**. More: [Play tic-tac-toe against an AI](play-tictactoe.md).

## 5. Save, load and update

- **Save as usual.** The board, seats and settings are saved; your API key never is.
  Settings are kept only when the game is saved: **Save & Play** in the scripting editor
  reloads the last saved game, so save first. Host chat says after each load whether settings
  were restored. After a load, press **Start AI** to continue.
- **Updates:** the panel's **Updates** section checks GitHub for a newer release when the save
  loads (at most every 6 hours) or when you click **Check now**. Nothing is downloaded or installed for you. See [Updating](updating.md).

## Optional: give the AI the rules

With the Connector you can upload a rulebook so it can serve short rule excerpts. See
[Add a rulebook](add-a-rulebook.md). Tic-tac-toe does not use rulebook lookups yet.

## When something goes wrong

- [Troubleshooting](troubleshooting.md) explains every message the panel can show and what to do.
- Keys never belong in chat, notes or scripts: TTS stores those in the save file.
