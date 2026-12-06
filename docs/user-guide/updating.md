# Updating MeepleMesh

MeepleMesh can tell the host when a newer version is published. It only **tells** you: it never
downloads, installs or replaces anything, and it never changes your saves.

Status: the notice is implemented in the SDK (`sdk/updates/`) and becomes visible in the host
settings once it is wired into the mod. It has not been tested inside Tabletop Simulator yet.

## What you will see

In the host settings, under **Updates**:

* **Up to date**, or **Update available on GitHub: X (installed Y)** with a link to the release
  notes. The link is plain text: select and copy it into your browser.
* **Prerelease** notices are labelled and may be unstable. Stable builds only show prereleases if
  you turn that on; the stable update is never a prerelease.
* **Update check unavailable** (offline, GitHub busy or rate limit reached): nothing is wrong with
  your game. Try **Check now** later.
* **Dismiss** hides the notice for that release; **Snooze 1 day** hides all notices for a day;
  **Turn update checks off** stops automatic checks (you can still press **Check now**).
* The Steam Workshop is not checked yet (no published item). When it is, a change detected only by
  timestamp is labelled that way, because it carries no version number.

Checks run when the table loads, at most every few hours, and never interrupt play.

## Safe update procedure

1. **Finish or pause the game** and save it as usual. Do not update in the middle of a session.
2. **Back up your save.** Copy the saved game file (and your mod folder) somewhere safe before
   changing anything. Updating never replaces a save for you.
3. **Read the release notes** (copy the link from the notice) for breaking changes.
4. **Get the new files yourself** from the GitHub Release page: download the ZIP, and compare
   its SHA-256 with `SHA256SUMS.txt` from the same release. Follow the `INSTALL` notes in the
   release to load the new scripts into a **new or copied** table first.
5. **Test on a copy.** Load your saved game copy, check the host settings show the new version,
   and try a short turn before using the update in a real session.
6. **Keep the old files** until you are happy. To roll back, load the backup save and the old
   files.
7. Workshop users: updating from the Workshop is done by Steam; the same backup advice applies.

Never run scripts from sources you did not expect, and never paste API keys into chat or notes.

See also: [developer notes](../developer/update-checks.md), [host setup](host-setup.md).
