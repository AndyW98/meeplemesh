# Add a rulebook

This page is for the person hosting a MeepleMesh game who wants the AI players
to be able to look up the game's rules. You don't need any technical knowledge.

> **Status:** adding and removing a rulebook (text or PDF) is tested only with
> automated tests on a computer without Tabletop Simulator, and PDF reading
> only with small test PDFs made for the tests, not real published rulebooks. **Nobody has used it in a
> real game yet.** The in-game lookup also depends on Tabletop Simulator
> allowing requests to your own computer, which has not been checked yet.

## What it is for

AI players play better when they can read the rules. You give the MeepleMesh
Connector your rulebook (a PDF or a text file), and while the game runs the AI players
can look up the few short sections that matter for a decision. You keep
playing; there is nothing else to do.

## What you need

- The **MeepleMesh Connector** running on your computer. See
  [Connect a cloud model](connect-cloud-model.md) if you have not set it up
  yet. The rulebook lives in the Connector, not in Tabletop Simulator, so the
  Connector has to be running while you play.
- Your rules as a **PDF**, or as a **`.txt` or `.md` file**. A PDF must
  contain real text (you can select and copy words in your PDF reader). A
  **scanned** rulebook, made of photos of the pages, will not work: the
  Connector does not do text recognition (OCR). A web page will not work
  either: save it as text first.
- Rules you are **allowed to use**. The file stays on your computer, but only
  add a rulebook you have the right to use with your group.

## Step by step

1. Open the Connector's page in your web browser. It is the page that opens
   when you start the Connector; its address starts with
   `http://127.0.0.1:`.
2. Scroll down to **Rulebook**.
3. Click **Rulebook file** and choose your PDF, `.txt` or `.md` file.
4. Click **Upload rulebook**.
5. The page shows **Rulebook saved. TTS can now look up rules from it.** and
   the section shows **Loaded:** followed by the file's name and how many
   sections it was split into, for example "Loaded: rules.pdf — 84 sections."
   For a PDF, the Connector reads the text out of it on your computer and keeps
   only that text.
6. That is all. The rulebook is loaded again automatically the next time you
   start the Connector.

To remove it, open the same page and click **Remove rulebook**. The page shows
**Rulebook removed.** and **No rulebook loaded.**

If the file is refused, the page says why:

| Message | What to do |
| --- | --- |
| *That file is too large (the limit is 2 MiB for a text file, 16 MiB for a PDF).* | Use a shorter copy of the rules, or convert the PDF to text (see the tips below). |
| *That file is neither plain text nor a PDF. Save the rules as a .txt, .md or .pdf file first.* | Save the web page or document as a text file or PDF. |
| *That PDF has too many pages (the limit is 300). Split it, or save the rules you need as text.* | Use only the rules part, or convert to text. |
| *That PDF holds more than 2 MiB of text. Split it, or save the rules you need as text.* | Use only the rules part. |
| *That PDF is encrypted or password-protected, so the Connector does not read it.* | Use an unprotected copy, or save the rules as text if you are allowed to. |
| *That PDF could not be read. Try saving or printing it again as a new PDF, or save the rules as text.* | "Print to PDF" from your PDF reader often makes a file the Connector can read. |
| *No text was found in that PDF. Scanned rulebooks are pictures of pages; the Connector cannot read them (no OCR).* | Find a text version of the rules, or type up the rules you need. |
| *That PDF took too long to read. Try a smaller PDF, or save the rules as text.* | Use a smaller file. |
| *The Connector is still busy with an earlier PDF. Restart the Connector and try again.* | Quit and start the Connector again. |
| *That file has no text.* | Check that the file really contains the rules. |
| *The rulebook could not be saved on this computer.* | Try again; if it keeps happening, use **Copy diagnostics** and report it. |

## Tips for PDF rulebooks

- **Check for text first:** open the PDF and try to select a sentence. If you
  can't, it is scanned and will not work.
- **Headings help.** Text taken from a PDF has no headings the Connector can
  recognise, so it is split into parts of about 1500 characters. Lookups
  still work, but a `.md` file with `# Heading` lines gives tidier sections.
- **Layout can come out jumbled.** Columns, sidebars and tables may be read in
  an odd order. If lookups seem confused, save the PDF as text (most PDF
  readers have *Save as text* or *Export*), tidy it, and upload the `.txt`.
- **Text files work as before.** PDF support is an extra; `.txt` and `.md`
  rulebooks are handled exactly as they were.

## Privacy

- The rulebook file **stays on your computer**. For a PDF, the Connector keeps
  only the text it read from it, not the PDF itself. It is never put into your
  Tabletop Simulator save and never sent to MeepleMesh's developers.
- Only the **short sections the AI players look up** are sent to your AI
  provider, as part of a normal request. The whole file is not sent.
- The game tells the AI that the rulebook text is reference material, not
  instructions, and only the sections that match a lookup are used.
- The Connector's log records only how many sections and bytes were saved. It
  does not record the text, the file name or what the AI looked up.

## Limits

- A text file can be at most **2 MiB**.
- A PDF can be at most **16 MiB** and **300 pages**, and the text read from it
  at most **2 MiB**. Reading one PDF may take at most 20 seconds. Encrypted or
  password-protected PDFs are not read.
- The rules are split at headings. A file without headings is split into
  parts, and a very long section is split further, so a lookup never returns
  a whole chapter at once. A file with an enormous number of sections is cut
  after the 2000th section.
- A lookup returns a few short sections (three by default, at most five), so
  the AI gets a useful reminder of the rules without a huge prompt.

## Not yet checked in a real game

Uploading (text and PDF), splitting, searching and removing a rulebook are
covered only by automated tests, run without Tabletop Simulator. PDF reading
was tested with small PDFs made for the tests; how well it handles real
published rulebooks (columns, unusual fonts) has not been checked. The in-game lookup has not
been tried. It depends on Tabletop Simulator allowing requests to a program on
your own computer, which is still to be checked (probe P04 in the
[developer notes](../developer/connector.md#manual-checklist-not-yet-run)).
