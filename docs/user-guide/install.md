# Install

MeepleMesh is installed into **your own local TTS save**, in one of two ways. Only the host needs
it.

- **A game built for MeepleMesh** (the tic-tac-toe example, or an empty table): paste its Global
  script and UI, as on this page.
- **An existing mod with its own scripting** (for example a Workshop game): don't touch its Global
  script. Add the MeepleMesh controller object instead: see
  [Add MeepleMesh to an existing mod](add-to-existing-mod.md). New here? [Getting started](getting-started.md) covers the whole path from
install to a first game.

!!! warning "Not yet checked in TTS"
    These steps match the `INSTALL.md` shipped in every release, but they have not been checked in
    a real TTS game yet. In particular, where TTS shows the Global UI editor depends on the TTS
    version.

## 1. Download a release

From the [latest GitHub Release](https://github.com/AndyW98/meeplemesh/releases/latest), download:

| File | What it is |
| --- | --- |
| `meeplemesh-<version>.zip` | The mod: `global.lua` and `global.xml` (Global install), `controller.lua` (controller object for an existing mod), a manifest and `INSTALL.md` |
| `meeplemesh-<version>-INSTALL.md` | The same installation notes as a separate file |
| `SHA256SUMS.txt` | Checksums for every file in the release |
| `meeplemesh-connector-<version>-<system>.zip` / `.tar.gz` | Optional: the Connector, only needed for cloud models ([Connect a cloud model](connect-cloud-model.md)) |

Releases are built and published automatically after changes reach `main`. Nothing is published to
the Steam Workshop. The [changelog](https://github.com/AndyW98/meeplemesh/blob/main/CHANGELOG.md)
lists what changed in each version.

## 2. Check the download

In the folder with the downloads:

- Linux: `sha256sum -c --ignore-missing SHA256SUMS.txt`
- macOS: `shasum -a 256 -c --ignore-missing SHA256SUMS.txt`
- Windows PowerShell: `Get-FileHash meeplemesh-<version>.zip -Algorithm SHA256`, then compare the
  result with the matching line in `SHA256SUMS.txt`.

## 3. Make a local save

1. In TTS, load the game you want to use, or an empty table.
2. Games > Save & Load > **Create** a new save, for example `MeepleMesh`.
3. Load that save.

Never install MeepleMesh into a subscribed Workshop mod itself, and never upload the result to the
Workshop.

## 4. Paste the script and UI

1. Unzip `meeplemesh-<version>.zip`.
2. Open the scripting editor (top bar **Scripting** or **Modding** > Scripting) and select the
   **Global** tab.
3. Replace its contents with `global.lua` from the ZIP.
4. Open the Global **UI** (XML) editor and replace its contents with `global.xml` from the ZIP.
5. Click **Save & Play**.
6. Save the game (Games > Save & Load > Save) so the script is kept.

If your save's Global script already holds other code (for example a game's own scripting), don't
replace it: use the controller object instead, see
[Add MeepleMesh to an existing mod](add-to-existing-mod.md).

## 5. Check it loaded

- Host chat shows `[MeepleMesh] MeepleMesh <version> (stable) loaded`.
- The host sees a **MeepleMesh** button at the top centre, below the menu bar. It opens the host settings panel, and
  the panel's top line shows the same version.
- For tic-tac-toe, a 3 by 3 grid and the X and O pieces appear in the middle of the table.

Next: [connect a model](host-setup.md#connect-a-model).

## Security notes

- Never type an API key into a script, notebook, note or chat: TTS stores those in the save file.
- TTS's editor port (39999) lets any local program run code in the loaded game. Block inbound
  connections to it from other machines.

## For developers

Build from source and push the bundle straight into a loaded local save with `make deploy` (or
preview with `make deploy-dry-run`). See [Building](../developer/building.md).
