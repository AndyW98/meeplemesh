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
   Global script or the Global UI.
4. Save the game (Games > Save & Load > Save).

## Check it loaded

- Host chat shows `[MeepleMesh] MeepleMesh <version> (stable) loaded`.
- The host sees a **MeepleMesh** button at the top right, next to the mod's own buttons, which all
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
  that seat's own view (its own hand in full, other hands as counts, hidden zones left out). In
  this version an AI seat cannot move pieces yet: its move is handed to the humans at the table.
  Moving pieces and the turn controls come with the generic table actions (issue #16).
- **Tic-tac-toe** and other games built for MeepleMesh keep using the
  [Global install](install.md#4-paste-the-script-and-ui).

## If something goes wrong

- If the mod's own UI looks wrong after adding the controller, load the save again **without
  saving**, delete the controller and tell us in an issue.
- Use only one controller per save.
