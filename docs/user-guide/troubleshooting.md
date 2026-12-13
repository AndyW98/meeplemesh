# Troubleshooting

!!! warning "Planned"
    Entries will be added as features ship and are tested in game.

| Symptom | Likely cause | Status |
|---|---|---|
| Setup guide says "Waiting for Tabletop Simulator: click Allow in its network prompt" | Tabletop Simulator holds the connection to the Connector until you allow it. Click **Allow** in the prompt (or the **shield icon** at the bottom left, next to chat) for the address and port the guide names. The guide asks the first port for up to a minute before it tries the Connector's other ports, so normally only one prompt appears. Nothing to allow? Check that the Connector is running. | implemented, mocked tests only (not yet checked in TTS, #86/#87) |
| Setup guide says "The Connector is not running yet" | The connection was refused: the Connector is not running. Start it (setup steps 1 and 2); the guide checks again by itself. | implemented, mocked tests only (not yet checked in TTS) |
| Panel stays on "Testing connection..." (or "Looking for the MeepleMesh Connector...") | Tabletop Simulator may be waiting for you to allow the address. Click the **shield icon** at the bottom left of the screen (next to chat) and allow the host and port the panel names; the test continues. | implemented; checked in TTS v20.0.2 beta for a loopback test (#58) |
| Game section says "AI ready: press Start AI" after a successful connection test | The AI never starts by itself, also after loading a save. Press **Start AI**. | implemented; checked in TTS v20.0.2 beta (#57) |
| Panel says "AI paused. ...AI move did not go through" after loading | A move failed before the save. Press **Start AI**: it asks the model for that move again. | implemented; checked in TTS v20.0.2 beta (#57) |
| Panel says "...AI move needs you: the model service refused the API key" | The key is wrong, expired or missing. Fix it (in the Connector, or your model service), then press **Retry AI move**. | implemented, mocked tests only (not yet checked in TTS) |
| Panel says "...the model service rejected the request" | The address or model name is wrong. Check them in the MeepleMesh panel, then press **Retry AI move**. | implemented, mocked tests only (not yet checked in TTS) |
| Panel says "...the model service is not answering" | Your model server or the MeepleMesh Connector is not running, or the network is down. Start it, then press **Retry AI move**. The game is unchanged. | implemented, mocked tests only (not yet checked in TTS) |
| Panel says "...the model did not answer in time" | The model is slow. Press **Retry AI move**, or set a longer timeout in the panel. | implemented, mocked tests only (not yet checked in TTS) |
| Panel says "...the model kept choosing moves that are not allowed" | The model could not give a legal move three times. Press **Retry AI move**, or make the move on the board yourself (accept it under **Disputed moves**), or make the seat Human. | implemented, mocked tests only (not yet checked in TTS) |
| Panel says "...something went wrong while asking the model" | An internal error. Press **Retry AI move**, or make the move yourself. If it keeps happening, report it (without keys). | implemented, mocked tests only (not yet checked in TTS) |
| A tic-tac-toe pawn lies on its side in its home slot | Physics can tip a piece after spawning or **New game**. MeepleMesh stands tipped pieces up again in their place about two seconds after it moves them (never while a player holds one). If one keeps falling, stand it up by hand. | implemented, mocked tests only (not yet checked in TTS, #104) |
| Chat says "That move was put back" | The piece was dropped off the grid or back where it was. Drop it on an empty cell when it is your turn. | implemented, mocked tests only (not yet checked in TTS) |
| Chat says "A move by ... was not allowed by the rules" | Someone moved against the rules. The host chooses **Accept** or **Revert** under **Disputed moves**; the AI waits meanwhile. | implemented, mocked tests only (not yet checked in TTS) |
| Chat says "The saved game could not be loaded" | The saved game was damaged or from another game. A new game started. | implemented, mocked tests only (not yet checked in TTS) |
| Generic game window says "AI ready: press Start AI" | The AI never acts by itself, also after loading. Press **Start AI** in the Generic game window. | implemented, mocked tests only (not yet checked in TTS) |
| Generic game window says "Whose turn: no one" and the AI does nothing | MeepleMesh cannot tell whose turn it is in an unknown game. Press **Next seat** until the right seat has the turn. | implemented, mocked tests only (not yet checked in TTS) |
| Generic game window says "An AI seat waits for the answer to its question" | The AI asked something. Answer it in the field under **AI questions** (Enter), or press **Skip**. Start AI does not ask again meanwhile. | implemented, mocked tests only (not yet checked in TTS) |
| Generic game window says "Last AI action failed: ..." or chat says "...AI action could not be carried out" | The action could not be done on the table (for example the object was gone or a TTS call failed). Nothing was half-done. Press **Retry AI move**, or **Next seat**. | implemented, mocked tests only (not yet checked in TTS) |
| Generic game window says "... reached 8 actions this turn" | The AI took many actions in one turn and waits. Press **Continue**, or **Next seat**. | implemented, mocked tests only (not yet checked in TTS) |
| Generic game window says "AI paused until the disputed moves are settled" | Someone objected to an AI move. Open the MeepleMesh panel and choose **Accept** or **Revert** under **Disputed moves** (or **Revert** in the Generic game window). | implemented, mocked tests only (not yet checked in TTS) |
| Chat says "...not everything could be put back, please fix the rest by hand" | A revert could not restore everything (a pressed button, or a card that went back into a container). Fix the rest on the table by hand. | implemented, mocked tests only (not yet checked in TTS) |
| `!object` or `!answer` in chat does nothing | The chat commands rely on `onChat` working in the controller object's script, which is not verified yet. The host can use **Object** and the answer field in the Generic game window instead. Spectators (grey) are ignored. | implemented, mocked tests only (UNVERIFIED in TTS) |
| Chat says "There is no AI move to object to" | No AI move is listed yet, or the game was loaded since (older moves cannot be objected to after a load). | implemented, mocked tests only (not yet checked in TTS) |
| Chat says "The saved generic-mode data could not be read" | The controller's saved generic-mode data was damaged. Handles, questions and allowed buttons start fresh; allow the buttons again. | implemented, mocked tests only (not yet checked in TTS) |
| Seat never answers | Provider endpoint unreachable or key missing; see the "needs you" entries above | planned |
| Script fails to load | Bundle too large or wrong version for the save | planned |
| Chat says "This save was made by a newer MeepleMesh version" | The save came from a newer MeepleMesh. Your settings are kept safe but not used. Update MeepleMesh to use them. | implemented, mocked tests only (not yet checked in TTS) |
| Chat says "The saved MeepleMesh settings could not be read" | The saved settings were damaged. MeepleMesh started with default settings. Set them up again and save. | implemented, mocked tests only (not yet checked in TTS) |
| Chat says "Some settings were not saved because they look like an API key" | A setting (for example a model name) contained something shaped like a key, or the key itself. Keys are never saved. Check that no key was pasted into another field, and re-enter the key after loading. | implemented, mocked tests only (not yet checked in TTS) |
| Chat says "Settings could not be saved" | Saving failed. Your previous save is kept. | implemented, mocked tests only (not yet checked in TTS) |

Never paste API keys into issues or logs. For development problems see
[Building](../developer/building.md).
