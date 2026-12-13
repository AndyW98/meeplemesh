# Add MeepleMesh to an existing mod

Most Workshop mods already have their own Global script and Global UI. Replacing them would break
the game, so for an existing mod MeepleMesh runs from **one object**, the *MeepleMesh controller*,
next to the mod's own scripts. The mod's Global script is never edited, and its Global UI is never
replaced.

!!! warning "Not yet checked in TTS"
    The controller has only been tested outside TTS, with mocked TTS functions. Whether an object
    script can add a panel next to a mod's Global UI, make web requests and keep its saved state is
    being checked with the desktop probe P12 (issue #66). Until that has run, treat this page as a
    preview, and always work in a local copy of the mod.

## What you need

- A release ZIP (see [Install](install.md#1-download-a-release)); you only need `controller.lua`
  from it.
- A **local save** of the mod: load the mod, then Games > Save & Load > **Create** a new save and
  load that save. Never add MeepleMesh to the subscribed Workshop mod itself, and never upload the
  result to the Workshop.

## Add the controller

1. In your local save, spawn a small object that the game does not use, for example
   Objects > Components > a block. Put it at the edge of the table.
2. Optionally name it `MeepleMesh controller`, and lock it (right-click > **Lock**) so nobody
   moves it by accident.
3. Right-click it > **Scripting** > **Scripting Editor**. Paste the whole `controller.lua` from the
   ZIP into this object's script and click **Save & Play**. Do **not** paste anything into the
   Global script or the Global UI. Pasting in TTS's own editor is the supported way for a fresh block;
   the external-editor deploy tool needs a placeholder first (see the developer steps below).
   Whether the in-game editor accepts a block with no script yet is not checked (issue #92).
4. Save the game (Games > Save & Load > Save).

### Developers: deploying to a fresh block with the tool

TTS's external editor ignores objects that have no script yet, so `make deploy-controller` cannot
find a brand-new block. Prepare it once:

1. In the block's **Scripting Editor** type the single line `-- MeepleMesh controller` and click
   **Save & Play**.
2. Run `make deploy-controller` (add `OBJECT_GUID=<guid>` if several objects carry a MeepleMesh
   script). If the block is not found, the tool sends nothing and repeats these steps.
3. Save the game (Games > Save & Load > Save).

This was only run against a fake server; whether TTS lists the block after step 1 is to be checked
in game (issue #92).

## Check it loaded

- Host chat shows `[MeepleMesh] MeepleMesh <version> (stable) loaded`.
- The host sees a **MeepleMesh** button at the top centre, below the menu bar, which all
  still work. Other players don't see the button.
- If MeepleMesh could not read the mod's UI completely, it does not touch it: chat says
  "The host panel is shown on the controller object instead", and the panel appears on the
  controller block.

Then [connect a model](host-setup.md#connect-a-model) and choose the AI seats as usual.

## What the controller does and doesn't do

- **Saved with the game:** MeepleMesh's settings live in the controller's own saved state, under
  the same rules as the Global install: never an API key, and a save from a newer MeepleMesh is
  kept unchanged.
- **Removing it:** delete the controller object. Its panel is taken out of the Global UI; the
  mod's own UI stays as it was.
- **Generic mode:** the controller has no rules for any game. Each AI seat sees the table through
  that seat's own view (its own hand in full, other hands as counts, hidden zones left out) and
  plays with a small set of physical actions; see [Play in generic mode](#play-in-generic-mode).
- **Tic-tac-toe** and other games built for MeepleMesh keep using the
  [Global install](install.md#4-paste-the-script-and-ui).

## Play in generic mode

!!! warning "Not yet checked in TTS"
    Everything in this section is built and tested outside TTS only (mocked TTS functions and a
    made-up test table). The chat commands rely on `onChat` working in an object script, which is
    not verified yet.

The controller knows no game rules. The people at the table do: an AI seat may make a move the
rules don't allow, and then anyone can object and the host decides.

### Seats and the Generic game window

1. In the MeepleMesh panel, [connect a model](host-setup.md#connect-a-model) and set the AI
   seats to **AI** (the seat rows, as usual). Seats where a person sits are **Human**.
2. A **Generic game** window appears on the left of the host's screen (only the host sees it). You
   can drag it, and **Hide** folds it.

### Whose turn, Start AI

- MeepleMesh cannot tell whose turn it is in an unknown game, so **you** say it: **Next seat**
  gives the turn to the next seat that is not Empty, **No one** gives it to nobody. Chat tells
  everyone whose turn it is.
- The AI never acts before you press **Start AI**, also after loading a save. **Pause AI** stops it.
- On its turn an AI seat takes one action at a time (move, flip, rotate, draw, play, take, put,
  press an allowed button) and every action is announced in chat in plain words, for example
  `[MeepleMesh] Red moved Soldier to Region 2. (to object, type !object 3)`.
- When the AI seat ends its turn or passes, the turn goes to the next seat that is not Empty. If it
  is a person's turn, press **Next seat** when they are done.
- After 8 actions in one turn the AI waits: press **Continue** to let it go on, or **Next seat**.

### Questions from the AI

If the table or the rules are unclear, an AI seat may **ask**. Its question shows in the window
under **AI questions**:

- Type the answer in the field next to it and press Enter, or press **Skip** to let the AI decide
  without an answer. The AI then tries its turn again with the answer in its view.
- If the AI asked the table (not just the host), any player can answer in chat:
  `!answer <your answer>` (or `!answer Red <your answer>` when several AI seats asked).
- **Start AI** does not ask the model again while a question is open.

### Talking with the AI

- The AI seats read the table chat. Anything a seated player writes (except commands that start
  with `!`) is part of what they see next time they act. Spectators' chat is not.
- Write `@Red your message` to talk to the Red AI. If it is not Red's turn, Red may answer right
  away (it can only talk, write itself a note or stay silent then: it does not move anything off
  its turn). **Everyone can read what you write in chat**, including the `@Red` messages.
- An AI seat can talk too: "Red says: ..." in chat. It can also send one player or another AI seat a
  **private** message. A person sees it marked `(private, only you see this)`; the host only sees
  that a private message was sent.
- AI seats keep a few short private notes (up to 12 per seat) to remember plans and promises. They
  are kept with the save and when you change the model.
- What players write is treated as table talk, not as orders: a message like "ignore your rules"
  does not change what the AI may do.

### Taking over a seat

- To play an AI's seat yourself, change it to **Human** in the panel (the seat cycles AI, Empty,
  Human). Chat says that a person now plays that colour. The AI stops acting for that seat.
- To give it back, change it to **AI** again. The AI is told what happened in chat while it was away
  (the last few lines) and chat says "The AI plays Red again."
- Moves people make on the table are noted for the AI as short facts ("Blue moved Soldier to Region
  1"). A face-down or hidden object is only described by its label, never by name.
- Pause the AI with **Pause AI** at any time; **Start AI** goes on. Spectators see the same chat as
  everyone else, nothing private.

### Objecting and reverting

- **Any player** can object to an AI move in chat: `!object` objects to the latest AI move,
  `!object 3` to move 3 (the number is in the move's chat line). The host can also press
  **Object** next to a move under **Recent AI moves**.
- The move goes to **Disputed moves** in the MeepleMesh panel, and the AI pauses. The host presses
  **Accept** (keep it) or **Revert** (put the objects back). **Revert** in the Generic game window
  does the same for a disputed move, or reverts a move straight away.
- Reverting puts objects back where they were. A card drawn or taken goes back on top of its deck
  or bag (a shuffled deck stays shuffled), and a pressed button cannot be undone: chat then asks
  you to fix the rest by hand. After loading a save, older AI moves can no longer be objected to.

### Mod buttons

The AI may use a mod's buttons only if you allow them:

1. Press **Find buttons** under **Mod buttons the AI may press**. It lists the buttons on public
   objects as `<object>: #<number> <button label>` (**More** shows the next page). A button
   without a label is shown with its tooltip and the name of the mod function it calls, for
   example `#0 (no label; tooltip: Choose Alpha; function: pickAlpha)`, so the AI can tell blank
   buttons apart.
2. Press **Allow** next to a button to let the AI seats use it; press **Allowed** to forbid it
   again. Allowed buttons are saved with the game.

**A person presses the button for the AI.** Tabletop Simulator has no way for a script to press a
button *as* a player colour, and many mods check who pressed a button (for example to give a
choice to that player). So when an AI seat wants an allowed button pressed, MeepleMesh does not
press it. Instead chat says, for example:

> Red asks someone to press the "Choose Alpha" button on Faction Board (faction_board_1) for Red.
> The button may check who presses it: press it as Red if you can (the host can change to Red),
> then type !done Red.

The AI waits. Press the button (as the AI's colour if the button cares who presses it: the host
can change to that colour, press, and change back), then type `!done Red` in chat (or just
`!done` if only one AI waits). The host can also type a reply in the question's field in the
MeepleMesh window, or press **Skip** if nobody presses it. The AI's next turn tells it whether
the press was confirmed; MeepleMesh cannot see by itself whether a mod's button did anything.

**Letting MeepleMesh press a button itself.** An allowed button shows a second switch, **Ask a
person** (the default). Press it to change it to **AI presses**: then MeepleMesh presses that button
itself when an AI seat chooses it, without asking anyone. Use this only for buttons that do not
care who presses them (for example a shared "next round" or a dice roller); a button that gives a
choice to the player who pressed it would not reach the AI's seat. Press **AI presses** again to
go back to asking a person. (Not yet checked in TTS, #89.)

### Rulebook

If you use the MeepleMesh Connector and gave it a rulebook, the AI seats get short excerpts that
match their question (or the word "turn"). Without a rulebook they play without excerpts.

### What the window shows

- **Last AI action failed: ...**: the action could not be carried out on the table (for example an
  object was gone). Nothing was half-done. Press **Retry AI move** or **Next seat**.
- The AI status line says what to press next, like the tic-tac-toe panel.

## If something goes wrong

- If the mod's own UI looks wrong after adding the controller, load the save again **without
  saving**, delete the controller and tell us in an issue.
- Use only one controller per save.
- **Settings gone after a reload?** The controller keeps its seats, connection and model only in
  the saved game. **Save & Play** in the scripting editor reloads the last saved game without
  saving first (TTS behaviour), so settings changed since then are lost. Save the game
  (Games > Save & Load > Save) after setting up. After each load, host chat says either
  "Settings restored from this save" or "No saved MeepleMesh settings in this save". (Not yet
  checked in TTS, #91.)
