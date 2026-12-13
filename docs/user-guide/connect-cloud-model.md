# Connect a cloud model

This page is for the person hosting a MeepleMesh game who wants the AI players
to use a **cloud AI provider** such as OpenAI or OpenRouter, with their own
API key. You don't need any technical knowledge.

> **Status:** the MeepleMesh Connector and the setup guide are tested only
> with automated tests on a computer without Tabletop Simulator. **Nobody has
> tried these steps in a real game, on Windows or on a Mac yet.** If something
> looks different from this page, please tell us (see
> [Something went wrong](#something-went-wrong)).

## What you need

- An account with a provider (for example OpenAI or OpenRouter) and an
  **API key** from it. The provider's website explains how to create one.
  Using a cloud model costs money on your provider account.
- A few minutes, once.

## Why there is a separate program

Tabletop Simulator stores a lot in your save files and shares parts of a game
with other players. To keep your API key safe, MeepleMesh never asks you to
type it into Tabletop Simulator. Instead, a small program, the **MeepleMesh
Connector**, keeps the key on your computer and adds it to the AI requests.
Only your own computer can talk to the Connector, and it only sends requests
to the provider you chose.

## Step by step

1. In Tabletop Simulator, click **MeepleMesh** (top centre, below the menu bar; only the host sees
   it). The **Connect a model** guide opens the first time. Later you can open
   it with **Setup guide** next to the Connection button.
2. Click **Cloud provider (uses MeepleMesh Connector)**.
3. **Get the Connector.** The guide shows the MeepleMesh download page
   address in a box. Click the box, press **Ctrl+A** and then **Ctrl+C**
   (on a Mac: **Cmd+A**, **Cmd+C**), open your web browser, paste the address
   into the address bar and press Enter. (Tabletop Simulator can't open your
   browser for you.) The address is
   `https://github.com/AndyW98/meeplemesh/releases/latest`.
   On that page, under **Assets**, download the file for your computer:

   | Your computer | File to download |
   | --- | --- |
   | Windows (most PCs) | `meeplemesh-connector-...-windows-x64.zip` |
   | Windows on an Arm laptop | `meeplemesh-connector-...-windows-arm64.zip` |
   | Mac with Apple silicon (M1 or newer) | `meeplemesh-connector-...-macos-arm64.zip` |
   | Mac with an Intel processor | `meeplemesh-connector-...-macos-x64.zip` |
   | Linux | `meeplemesh-connector-...-linux-x64.tar.gz` (or `-arm64`) |

   Not sure which Mac you have? Apple menu > **About This Mac**: "Chip: Apple"
   means Apple silicon, "Processor: Intel" means Intel.
   Each download is a ZIP or `.tar.gz` archive holding the program and
   `THIRD_PARTY_NOTICES.txt`, the licence notices for the open-source code
   inside it. Keep the notices file next to the program. On Windows, extract
   the ZIP first (right-click, **Extract All**), then open
   `meeplemesh-connector.exe`.
4. **Open the downloaded file.** Your computer will probably warn you, because
   the Connector is not signed with a paid certificate yet. See
   [Windows warning](#windows-windows-protected-your-pc) or
   [Mac warning](#mac-cannot-be-opened). A window opens that says
   *MeepleMesh Connector is running*. **Keep it open while you play**; close
   it to stop the Connector.
5. **Add your key.** A page opens in your web browser (if not, copy the
   address shown in the Connector window, it starts with
   `http://127.0.0.1:`). First **unlock** the page: type the six-digit
   **Settings code** shown in the Connector window (for example `865 540`) and
   click **Unlock**. Other programs on your computer can open this page too,
   but they cannot see that window, so only you can change your settings. The
   code changes each time the Connector starts; after five wrong tries the
   window shows a new one. Then choose your provider, paste your API key,
   optionally type a default model and set limits, and click **Save**. The page
   then shows "Key saved"; the key is never shown again. MeepleMesh refuses
   keys that are clearly too short or are examples such as `your-api-key`.
6. **Go back to Tabletop Simulator.** The first time, Tabletop Simulator asks
   whether MeepleMesh may connect to `127.0.0.1` (port `47326`) and the guide
   says *Waiting for Tabletop Simulator: click Allow in its network prompt.*
   Click **Allow** in that prompt (if you don't see it, click the **shield
   icon** at the bottom left of the screen, next to the chat button). The
   guide waits for you, then finds the Connector by itself and says
   **Connected**. Pick a provider if you want.
   To pick a model, click the **Model** button: a list of the provider's
   models opens, eight at a time. Type part of a name in the search box (for
   example `claude`, or `llama free` for models whose names hold both words)
   and press **Enter**; use **Previous** and **Next** to page, and click a
   model to choose it. Then click **Test connection**, then **Done**.

Next time, just start the Connector before playing (or tick **Start the
Connector when I log in** on its page). When you open the guide again it goes
straight to "Connected".

## Unsigned program warnings

### Windows: "Windows protected your PC"

1. In the blue window, click **More info**.
2. Check that the file name is the one you downloaded, then click
   **Run anyway**.
3. If your browser blocked the download itself, open the browser's downloads
   list and choose **Keep** (Edge: "..." > Keep > Show more > Keep anyway).

Windows may also ask whether to allow the program through the firewall. The
Connector only accepts connections from your own computer, so you can click
**Cancel**; it still works.

### Mac: "cannot be opened"

1. Double-click the `.zip` file; you get `meeplemesh-connector`.
2. Double-click `meeplemesh-connector`. macOS says it can't be opened because
   it is from an unidentified developer (or that Apple can't check it). Click
   **Done** or **OK**.
3. Open **System Settings > Privacy & Security**, scroll down to the message
   about `meeplemesh-connector` and click **Open Anyway**, then confirm with
   your password. (On older macOS: right-click the file, choose **Open**, then
   **Open**.)
4. A Terminal window opens and shows that the Connector is running. Keep it
   open while you play.

### Linux

Extract the archive and run `meeplemesh-connector` (double-click in most file
managers, or `./meeplemesh-connector` in a terminal).

### Checking the download (optional)

The release page also has `SHA256SUMS.txt` with a checksum for each file.
Windows: `certutil -hashfile <file> SHA256`; Mac/Linux: `shasum -a 256 <file>`.
The result must match the line for your file.

## What the guide's messages mean

| Message | What to do |
| --- | --- |
| *Waiting for Tabletop Simulator: click Allow in its network prompt.* | Tabletop Simulator asks before a mod connects to an address on your computer. Allow the address and port the guide names (shield icon at the bottom left, next to chat, if the prompt is hidden). If there is nothing to allow, check that the Connector window is open. |
| *The Connector is not running yet.* | Do steps 3 and 4. The guide keeps checking. This appears only when the connection was refused, so the Connector is really not there (or is on a port the guide cannot reach). |
| *The Connector is running, but no API key is saved yet.* | Do step 5. If you closed the page, copy the "Connector page" address from the guide into your browser. |
| *(Provider) rejected the API key saved in the Connector.* | Create or copy a fresh key on your provider's website and save it again on the Connector page. The guide notices by itself. |
| *The Connector is running, but cannot reach (provider).* | Check your internet connection, firewall or antivirus. |
| *(Provider) answered with an error.* | Wait a minute and click **Check again**. |
| *This Connector is newer than this MeepleMesh mod.* | Update the mod, or download the Connector from the same release as the mod. |
| *Tabletop Simulator blocked the connection to the Connector on this computer.* | See below. |

### TTS blocks the Connector

It has not been checked yet whether every Tabletop Simulator version allows
mods to talk to programs on your own computer. If the guide says Tabletop
Simulator blocked the connection, please report it (with your TTS version).
Meanwhile you can use a local model or the advanced option.

## Limits and costs

On the Connector page you can set the most requests per session, per day and
the most tokens per day (0 means no limit). When a limit is reached, the AI
players stop with a clear message until the next day or until you raise the
limit. The Connector counts requests and the tokens the provider reports; it
cannot see your bill, so also set a spending limit on your provider's website.

## Privacy

- Your key is kept in your computer's password store (Windows Credential
  Manager, macOS Keychain or the Linux keyring). If there is none, it is kept
  in a file only your user account can read, and the Connector page says so.
- Your key never goes into Tabletop Simulator, your saves, chat or other
  players' games.
- Only programs on your own computer can use the Connector. Other programs on
  your computer, other people logged in to it, and scripts in other Tabletop
  Simulator mods you load could use it too (and spend your provider credit or
  change the Connector's limits). They can't read your key. Set a spending
  limit on your provider's website and don't run the Connector on a shared
  computer.
- For "Other OpenAI-compatible service", the key only ever goes to the address
  it was saved with. If the address changes, the Connector deletes the saved
  key and asks you to paste it again.
- The AI requests (game information for the AI players) go to the provider you
  chose.

## Change or revoke your key

- **Use a new key:** create it on your provider's website, paste it on the
  Connector page and click **Save**. Then delete the old key on the
  provider's website.
- **Remove the key from this computer:** on the Connector page, click
  **Delete key** next to the provider.
- **If you think your key leaked** (you pasted it into chat, a screenshot, a
  bug report or a shared file): delete it on your **provider's website**
  first. That is the only step that stops a copy from working anywhere. Then
  create a new key and paste it on the Connector page.
- If the Connector page ever said your keys are kept in a file, look in the
  Connector's data folder for `keys.json` once your computer has a password
  store, and delete it after saving the key again.

More detail for developers: [security audit](../developer/security-audit.md).

## Something went wrong

On the Connector page, click **Copy diagnostics** and paste the result into a
bug report. It never contains your key. Don't post your key anywhere; if you
think it leaked, delete it on your provider's website and create a new one.

## Not yet checked in a real game

Every item in the manual checklist in the
[developer notes](../developer/connector.md#manual-checklist-not-yet-run) is
**not yet run**.
