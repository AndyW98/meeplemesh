# Play tic-tac-toe against an AI

MeepleMesh ships with tic-tac-toe as its optional reference game. It is small on purpose:
it shows the whole loop (you move a piece, the AI answers, MeepleMesh checks
every move). MeepleMesh checks moves here only because this game has a small
adapter; for other games the aim is that the AI plays on the table you already
have and players dispute illegal moves (in progress, see
[Generic sandbox](../developer/sandbox.md)).

> **Status:** the game is tested outside TTS against mocked TTS APIs and a
> scripted test model. **It has not been played in a real TTS game yet.**
> If something on this page does not match what you see, please report it.

## Before you start

1. Install MeepleMesh in **your own local save** ([Install](install.md)).
2. Open the **MeepleMesh** panel (top centre, below the menu bar; host only) and connect a model:
   a local model server, or a cloud model through the MeepleMesh Connector
   ([Host setup](host-setup.md), [Connect a cloud model](connect-cloud-model.md)).
   **Test connection** should say *Connected*.

When the save loads, MeepleMesh puts a 3 by 3 grid in the middle of the table,
five red cubes (**X**) on the left and four blue pawns (**O**) on the right.
These are ordinary TTS objects, nothing to download.

## Choose who plays

In the panel's **Seats** list there are two seats:

| Seat | Plays | Moves first |
| --- | --- | --- |
| **White** | X | yes |
| **Red** | O | no |

Click a seat's button to switch between **Human**, **AI** and **Empty**.

* **You against the AI:** sit at White and leave it **Human**; set Red to **AI**.
  To let the AI start, sit at Red instead and set White to **AI**.
* **AI against AI:** set both seats to **AI** and sit somewhere else (for
  example Blue), or just watch.

A player sitting at an AI seat blocks the AI: the panel says *AI seats can't
start* until you move or switch the seat to Human.

## Play

1. In the **Tic-tac-toe** section of the panel, press **Start AI**. The AI
   never sends a request before you do, including after loading a save.
2. On your turn, pick up one of your pieces and drop it on an empty cell. It
   snaps to the middle of the cell.
3. The AI answers by moving one of its pieces onto a cell. The panel shows
   whose turn it is, then *X wins*, *O wins* or *draw*.
4. **New game** clears the board and starts again with X.

### When a move is not allowed

* **Dropped off the grid**, or back where it was: the piece goes back, and
  only you see a short chat message.
* **Against the rules** (not your turn, the other player's piece, an occupied
  cell, moving a piece that is already placed): the move waits under
  **Disputed moves** in the panel, and the AI pauses. As host you choose
  **Accept** (the move stands; an occupied cell can still not be accepted) or
  **Revert** (the piece goes back). The AI carries on when no dispute is left.

### When the AI is stuck

If the model keeps giving moves that are not allowed, or does not answer,
MeepleMesh stops asking and the panel says *An AI move needs you*. Press
**Retry AI move** to ask again, or make the move for it on the board (it then
goes to **Disputed moves**, where you can accept it).

## Save and load

Save as usual. When you load, the board comes back as it was and the AI is
paused: press **Start AI** to continue. An answer the model was still working
on when you saved is thrown away, never applied. If an AI move had failed
before you saved, the panel says so and **Retry AI move** stays hidden while
the AI is paused: **Start AI** asks the model for that move again (#57).

## Privacy

Tic-tac-toe has no hidden information. The model sees the board, its own mark
and the list of free cells, nothing else. Your API key is never saved (see
[Host setup](host-setup.md#privacy-and-api-keys)).
