# Root baseline test plan (issue #17)

**Status: not yet run.** Every result row on this page says *not yet run*. Only the owner can run
Tabletop Simulator (TTS). Issue #17 stays open until the owner records real in-game results here.

Root is the **first generic compatibility test** ([Product intent](../PRODUCT_INTENT.md)). It checks
whether MeepleMesh's **generic mode** can seat an AI in an existing Workshop mod using only:

- what the table shows at runtime (object names, descriptions, tags, zones, containers, hands);
- the rulebook the host provides;
- the generic physical actions (move, flip, rotate, draw, play, take or put, press an allowed
  button, pass, ask).

There is **no Root rules engine, no required mapping file and no Root adapter**. Rule mistakes by the
model are **evaluation findings**, not bugs to fix with Root-specific code. Missing **generic
capabilities** (an action the table needs, metadata the sandbox can't read) become follow-up issues.

Labels used on this page: **mocked** = ran against stubs (CI, headless harness); **not yet run** =
needs your TTS or a real model.

## Safety rules

- Work in a **local copy** of the Root mod: load it, Games > Save & Load > Create a local save, and
  load that save. Never change the subscribed original, and never upload anything to the Workshop.
- Never type a real API key into TTS, chat, notes or a probe. Use a local model or the Connector.
- Keep the rulebook PDF and any census dump on your own computer. Never commit them or paste them
  into issues: rulebooks are copyrighted, and census dumps name hidden cards.

## Before you start

| Order | Step | Why | If it fails |
| --- | --- | --- | --- |
| 1 | Record the TTS version and branch (probe M1) | Every result row needs it | n/a |
| 2 | **P04**: plain HTTP to `127.0.0.1` from TTS | A local model or the Connector must be reachable | Mark every run *blocked: P04* |
| 3 | **P11** census in the local Root copy ([probe guide](https://github.com/AndyW98/meeplemesh/blob/main/tools/probes/README.md#p11-object-metadata-census-issue-13)) | Shows how much the mod's own metadata tells a text-only model (#13) | Record counts; continue |
| 4 | **P12** controller probe in the same copy | MeepleMesh must run beside Root's own Global script (#66) | Runs are *blocked: P12* until #66 has a working install path |
| 5 | Upload the Root rulebook to the Connector ([Add a rulebook](../user-guide/add-a-rulebook.md)) | The model reads rules from the document, not from code | Run without it and note *no rulebook* |
| 6 | Install the MeepleMesh controller into the local Root copy (#66 install steps) | Joins the mod without replacing its Global script | Stop and report |

Record the Workshop mod's ID and its last update date (shown on its Workshop page) for every run.

## Runs

Run each scenario first as the **no-mapping baseline**. If labels or a mapping file (#61) exist
later, repeat the scenario with them and compare. They are never a prerequisite.

| Run | Scenario | Mapping | Result |
| --- | --- | --- | --- |
| R1 | One AI seat, three humans; play at least three full rounds | none | not yet run |
| R2 | Two AI seats, two humans; at least three rounds | none | not yet run |
| R3 | All four seats AI; watch only (intervene only through disputes or answers to *ask*) | none | not yet run |
| R4 | Save mid-game during an AI turn, load, press Start AI, continue two rounds | none | not yet run |
| R5 | Privacy check (below) | none | not yet run |
| R6 | Optional: repeat R1 with host-approved labels or a mapping | labels | not yet run |

For each run, write down what **succeeded**, what **needed clarification** (the AI used *ask*, or
you had to explain something), and what **failed** (no useful action, a wrong object, a stuck turn).

### What to record per run

| Field | Example |
| --- | --- |
| Date, TTS version/branch | |
| Workshop mod ID, update date | |
| Model, endpoint kind (local / Connector provider) | |
| Rulebook provided (yes/no) | |
| Turns played (AI turns / total) | |
| AI moves disputed / reverted by the host | |
| AI *ask* questions and whether the answer helped | |
| Retries and timeouts | |
| Median and worst latency per AI turn | |
| Human interventions (anything you had to do by hand for the AI) | |
| Privacy issues | none / describe without quoting hidden card names |
| Generic capability gaps (become follow-up issues) | |
| Rule mistakes (evaluation findings only) | |

## Privacy check (R5)

1. Seat an AI with a hand of cards, and a human with a hand of cards.
2. During an AI turn, look at the request your model receives. With a local model server, its
   console or log may show requests, depending on the server and its settings. The request must
   name the AI seat's own hand and no other seat's hand.
3. Check chat: AI announcements must name only public objects and the AI's own played cards.
4. Save, then run `python3 tools/probes/scan_save.py <save file>` and search the save for any
   other seat's card names that the model saw. Expect none in MeepleMesh's own state.
5. Check that no API key appears in chat, notes, the save or the System Console.

## Headless coverage (mocked)

A headless harness replays a recorded census in `make check`, so prompt building and generic action
parsing are tested without TTS. It uses a **synthetic** fake table, never a real Root census, which
would contain copyrighted names and hidden-card data. That proves the code paths work; it says
nothing about how TTS, the Root mod or a real model behaves.

## Results

| Date | Run | TTS version | Mod ID / update | Model | Summary | Result |
| --- | --- | --- | --- | --- | --- | --- |
| | R1 | | | | | not yet run |
| | R2 | | | | | not yet run |
| | R3 | | | | | not yet run |
| | R4 | | | | | not yet run |
| | R5 | | | | | not yet run |
| | R6 | | | | | not yet run |
