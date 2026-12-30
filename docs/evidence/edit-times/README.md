# Edit times UX: evidence

Moving lap points after the run, on iOS and the PWA. UX only: no engine, wire, fold or
api_level change.

## Audit (before, on main 948d4d4a)

- **Reaching it:** only through the entry page's "Edit all times…" (`ios-before-entry-*`,
  `pwa-before-entry-*`). The lap table's rows weren't tappable, the entries list had no
  shortcut, and the stop toast offered only Resume.
- **Editing a boundary:** each time was a text field (iOS `yyyy-mm-dd hh:mm:ss`) or a
  `datetime-local` (PWA). Moving a lap 30 s meant selecting and retyping the seconds on a
  phone keyboard (`ios-before-sheet-*`, `pwa-before-sheet-*`), and the sheet opened at the
  top, so the lap you meant was a scroll away.

## After

- **Lap table:** each segment row's time is a button (accent and a pencil) that opens the
  editor at that segment's end. It scrolls there, marks it, and puts focus (VoiceOver on iOS,
  keyboard on the PWA) on its steppers (`*-sheet-from-row-*`).
- **Steppers:** −1 min, −10 s, −1 s, +1 s, +10 s and +1 min under every time. Durations and
  the total follow live. Steps are clamped by the server's rules (onto a neighbour's exact
  instant, never across it), and a step that can't move is disabled. At accessibility sizes
  they wrap to two rows of three (`*-xxxl`, `*-large-text`).
- **Entries list:** "Edit times" on timed entries. iOS: a leading swipe, the long-press menu
  and a VoiceOver action. PWA: a link per card and an icon in the table. Both open
  `…/entries/<id>?times=1`, which opens the editor once (`pwa-after-entries-list.png`).
- **After Stop:** the stop toast offers **Adjust times** beside Resume
  (`ios-after-stop-toast-adjust-times.png`, `pwa-after-stop-toast.png`). It's the shared
  `showStopOutcome`, so the home card's Stop gets it too, with no `ActiveTopicCard` edit.

## Screenshots

- `ios/`: `ios-{before,after}-{entry,sheet}-{light,dark,xxxl}.png`,
  `ios-after-sheet-from-row-{light,dark,xxxl}.png`, `ios-after-stop-toast-adjust-times.png`.
  They are UI-test attachments (`EditTimesShotsUITests` ran on a main build for "before", and
  `EditTimesUITests`), exported from the xcresult.
- `pwa/`: `pwa-{before,after}-{entry,sheet}-{light,dark,large-text}.png`,
  `pwa-after-sheet-from-row-*`, `pwa-after-sheet-nudged-*` (Dress 4:30, Breakfast 1:30),
  `pwa-after-entries-list.png` and `pwa-after-stop-toast.png`. These come from
  `scripts/pwa-edit-times-shots.mjs`: headless system Chrome, a fresh profile, 390 px, Vite on
  127.0.0.1, with only `/api/v1/` faked.

## Tests

- **iOS UI** (own clone, `-QuickrUITest` fake server), targeted classes
  `EditTimesUITests`, `EditTimesShotsUITests`, `TimingUITests`, `EditTests`, `EntriesTests` and
  `RunUITests/testStopToastOffersResume`: **29 tests, 29 passed**
  (`xcresults/ui-targeted.*.json`; uptime 11:15 load 7.27, 11:25 load 7.06). After the stepper
  capsule fix, `EditTimesUITests`, `EditTimesShotsUITests` and `TimingUITests` were rerun:
  **6 passed** (`xcresults/ui-after-stepper-fix.*.json`; 11:26 load 7.28, 11:30 load 8.72).
  - `testALapRowOpensItsEndAndTheSteppersMoveItThirtySecondsEarlier`: Dress's row, then −10 s ×3.
    Dress 4:30 and Breakfast 1:30 live, the total stays 13:00. After the save the entry rows and
    the Overview's Dress median show 4:30.
  - `testTheListOpensEditTimesAndAStepperStopsAtTheNeighbour`: Breakfast −1 min clamps onto
    Dress's end; −1 s and −1 min are then disabled.
  - `testTheStopToastAdjustsTheRunsTimes`: Stop, then Adjust times opens Edit all times.
  - `TimingUITests.testEditTimesThenTheStatsShowTheNewMedian` now scrolls to Teeth's end and the
    total, because the taller rows put them below the fold.
- **QuickrKit host** `swift test --filter "TimingEditNudgeTests|DeepLinkTests|TimingEditTests|TimingEditModelTests|ToastTests"`:
  79 tests in 7 suites passed (after the Codex round 2 fixes).
- **PWA** `heavy.sh make check-frontend` (after the Codex round 4 fix): 93 files, 2414 tests passed,
  plus format, lint, types and build. The new tests are in `EntryEditPage.test.tsx` ("Edit times steppers": `?times=1`
  and −10 s ×3 then save, the clamp at the neighbours, the lap row's focus), in
  `EntriesPage.test.tsx` (the Edit times link, hidden while a remove is queued) and in
  `Toast.test.tsx`.
- **Mutation checks** (upper clamp removed from `nudgeTarget`, restored from a copy and
  verified with `cmp`):
  - PWA: "clamps at the neighbours…" failed (1 failed, 2 passed).
  - Swift: `TimingEditNudgeTests` failed 2 of 6.

## Codex review

- Round 1: `reviews/codex-r1.md`. Every finding was fixed:
  - **P1** (PWA Adjust times raced the stop's sync): the entry page now keeps the `?times=1`
    request in state. While this run's events are still queued it shows "Waiting for this run to
    sync…", then loads the entry and opens the editor. Test: "Adjust times on a run still
    syncing…".
  - **P2** (clamps skipped past an unparseable neighbour): on both clients the bounds now walk
    each order the check keeps, to the nearest neighbour that parses. Tests:
    `skipsANeighbourThatDoesntParseAndBoundsByTheNextOne` (Swift), and on the PWA the
    `withNudge` suite in `timingEdit.test.ts` (6 tests).
  - **P2** (the PWA read `times` only on mount): each arrival, by location key, is now one
    request, counted by `TimingSection`. Test: "opens the editor on each arrival, also on the
    same page".
  - **P2** (iOS could auto-open before a queued remove was seen): the auto-open now also waits
    on `!actions.holdsEditTimes`. `readQueuedRemove()` already ran before the screen showed, and
    `removeQueued` closes an open sheet anyway; the gate makes it independent of modifier order.
  - **P3** (row hit areas and link names): the spec now states the deliberate difference (iOS:
    the whole row is the button; PWA: the time). The PWA list links are named "Edit times, entry
    from <time>".
- The iOS UI rerun after the fixes (`EditTimesUITests`, `TimingUITests`, `EditTests`): **17/17
  passed** (`xcresults/ui-codex-r1-fixes.*.json`; uptime 11:42 load 3.90, 11:48 load 5.01).
- Round 2: `reviews/codex-r2.md`. It confirmed the segment clamp, the accessibility and the
  spec fixes, and raised:
  - **P1** (iOS could auto-open on the pre-ack times right after a remove's ack, if the outbox
    observer clears the hold before the entry observer delivers the new revision): **justified,
    not changed.** The sheet already guards this. A newer revision seen while it's open marks the
    draft stale ("These times changed since you opened them", Reload), and a save against the old
    revision gets a 409 `stale_revision`. Nothing stale is saved. The manual "Edit all times…"
    button has the same window and the same guard.
  - **P2** (a pause start's floor): **fixed** on both clients. A pause start is floored by the
    last parsed pause *end* or the start, never a pause start, as the check does. Tests:
    `aPauseStartsFloorSkipsAPreviousPausesStart` and "floors a pause start at the last pause
    end…".
  - **P2** (a handled request could reopen later): **fixed.** `TimingSection` reports a handled
    request and the page clears it; requests are numbered from a counter that only goes up. Test:
    "a handled request is spent…" (mutation: without the clear it fails).
  - **P2** (acting before the outbox loaded): **fixed.** The page keeps its spinner while the
    entry failed and the outbox hasn't loaded, and refetches when this run's queued events clear.
    `TimingSection`'s auto-open waits for `loaded`.
- Round 3: `reviews/codex-r3.md`. One finding: if this run's queued stop cleared while the first
  entry fetch was still in flight, a pre-sync 404 could stand.
- Round 4: `reviews/codex-r4.md`. The first fix (a plain `refetch()`) didn't hold: with no cached
  data, TanStack joins the in-flight fetch. **Fixed:** when this run's queued events clear, the
  page cancels any in-flight entry fetch, then refetches. Test: "a fetch in flight when the stop
  syncs…" (mutation: without the cancel it fails).
- Round 5: `reviews/codex-r5.md`: **No findings.**
