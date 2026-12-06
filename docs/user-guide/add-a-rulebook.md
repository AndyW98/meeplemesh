# Add a rulebook

This page is for the person hosting a MeepleMesh game who wants the AI players
to be able to look up the game's rules. You don't need any technical knowledge.

> **Status:** adding and removing a rulebook is tested only with automated
> tests on a computer without Tabletop Simulator. **Nobody has used it in a
> real game yet.** The in-game lookup also depends on Tabletop Simulator
> allowing requests to your own computer, which has not been checked yet.

## What it is for

AI players play better when they can read the rules. You give the MeepleMesh
Connector a text copy of your rulebook, and while the game runs the AI players
can look up the few short sections that matter for a decision. You keep
playing; there is nothing else to do.

## What you need

- The **MeepleMesh Connector** running on your computer. See
  [Connect a cloud model](connect-cloud-model.md) if you have not set it up
  yet. The rulebook lives in the Connector, not in Tabletop Simulator, so the
  Connector has to be running while you play.
- Your rules as a **`.txt` or `.md` file**. A PDF or a web page will not work:
  convert it to plain text first (most PDF readers and word processors can
  save as text).
- Rules you are **allowed to use**. The file stays on your computer, but only
  add a rulebook you have the right to use with your group.

## Step by step

1. Open the Connector's page in your web browser. It is the page that opens
   when you start the Connector; its address starts with
   `http://127.0.0.1:`.
2. Scroll down to **Rulebook**.
3. Click **Rulebook file** and choose your `.txt` or `.md` file.
4. Click **Upload rulebook**.
5. The page shows **Rulebook saved. TTS can now look up rules from it.** and
   the section shows **Loaded:** followed by the file's name and how many
   sections it was split into, for example "Loaded: rules.md — 84 sections."
6. That is all. The rulebook is loaded again automatically the next time you
   start the Connector.

To remove it, open the same page and click **Remove rulebook**. The page shows
**Rulebook removed.** and **No rulebook loaded.**

If the file is refused, the page says why:

| Message | What to do |
| --- | --- |
| *That file is too large (the limit is 2 MiB of text).* | Use a shorter copy of the rules. |
| *That file is not plain text. Save the rules as a .txt or .md file first (PDFs need converting).* | Convert the PDF or web page to a text file. |
| *That file has no text.* | Check that the file really contains the rules. |
| *The rulebook could not be saved on this computer.* | Try again; if it keeps happening, use **Copy diagnostics** and report it. |

## Privacy

- The rulebook file **stays on your computer**. It is never put into your
  Tabletop Simulator save and never sent to MeepleMesh's developers.
- Only the **short sections the AI players look up** are sent to your AI
  provider, as part of a normal request. The whole file is not sent.
- The game tells the AI that the rulebook text is reference material, not
  instructions, and only the sections that match a lookup are used.
- The Connector's log records only how many sections and bytes were saved. It
  does not record the text, the file name or what the AI looked up.

## Limits

- A file can be at most **2 MiB** of text.
- The rules are split at headings. A file without headings is split into
  parts, and a very long section is split further, so a lookup never returns
  a whole chapter at once. A file with an enormous number of sections is cut
  after the 2000th section.
- A lookup returns a few short sections (three by default, at most five), so
  the AI gets a useful reminder of the rules without a huge prompt.

## Not yet checked in a real game

Uploading, splitting, searching and removing a rulebook are covered only by
automated tests, run without Tabletop Simulator. The in-game lookup has not
been tried. It depends on Tabletop Simulator allowing requests to a program on
your own computer, which is still to be checked (probe P04 in the
[developer notes](../developer/connector.md#manual-checklist-not-yet-run)).
