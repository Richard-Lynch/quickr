# Epic: the run experience, from TestFlight feedback (Dec 2026)

**Epic:** https://github.com/Richard-Lynch/quickr/issues/433

**Status:** filed on GitHub on 2026-12-30, from revision 3 of the draft (2026-12-29, the owner's
answers to Q1 to Q5 folded in, section 6). Every item below has an issue, linked beside its id
and listed in section 7; the issues are the live record of state, this file is the plan as
agreed. The feedback inbox is triaged: each item has a status and an issue URL. Source: the
TestFlight submissions for the app, read from App Store Connect on 2026-12-29 (14 screenshot
notes from 2026-12-03 to 2026-12-28, 1 crash from 2026-10-21), every screenshot viewed, plus
six notes from 2026-12-29 read from the feedback inbox (F16 to F21).

## 1. What the feedback says, in one paragraph

Every note but one is about a **timed run on the Smoke topic** (Inhale → Hold →
Rest laps). The run works; what's missing is (a) a run screen that beats the
home card, (b) seeing the run as a **timeline** and editing it by dragging,
(c) the phone and Live Activity keeping up with you, (d) stats that answer
"how many, and is it trending", with a way to mark bad data, and (e) structure
above the lap (bowls, "super-laps", targets). Nothing reports data loss.

## 2. Inventory

IDs are stable: F1 is the oldest note, F14 the newest, C1 the crash. Notes with
several asks are split (F1a to F1f). F15 came from chat on 29 Dec, not TestFlight.

| ID  | Date   | Screen             | What you said (short)                                                                                                                                       | What is actually going on                                                                                                                                                                                          | Goes to                                                           |
| --- | ------ | ------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ----------------------------------------------------------------- |
| F1a | 3 Dec  | Run screen         | Targets or budgets of time per lap type across the session                                                                                                  | Nothing like it exists; lap types have alerts only                                                                                                                                                                 | M6-2                                                              |
| F1b | 3 Dec  | Run screen         | A big blob to press and hold: times the hold, cuts laps on press and release                                                                                | New input mode; today every lap is a tap. Now a top priority, with the gesture you described (Q3)                                                                                                                  | M7-1, M7-3                                                        |
| F1c | 3 Dec  | Run screen         | "Time markers" that mark the timeline without changing the lap                                                                                              | No such event kind; needs a wire change                                                                                                                                                                            | M4-2                                                              |
| F1d | 3 Dec  | Run screen         | Every time point draggable, like the iOS video trimmer, start and end included                                                                              | The engine for this (move a boundary) is built and unmerged: PR 343                                                                                                                                                | M0-1, M4-1                                                        |
| F1e | 3 Dec  | Run screen         | Swipe to delete on lap rows                                                                                                                                 | Remove exists only on a stopped entry's detail                                                                                                                                                                     | M1-6                                                              |
| F1f | 3 Dec  | Run screen         | "Reverse" drawn over the two clocks                                                                                                                         | Total is the big clock, current lap the smaller one; you watch the lap                                                                                                                                             | M1-1                                                              |
| F2  | 4 Dec  | Home               | Active rows above Due now push search halfway down the page                                                                                                 | Order is Active now, Due now, Topics title, search                                                                                                                                                                 | M1-5                                                              |
| F3  | 4 Dec  | Home card          | Lap and total on two lines, a label column and a number column                                                                                              | Card's right side stacks "Lap 1", "TOTAL", "0:54" unaligned                                                                                                                                                        | M1-2                                                              |
| F4  | 5 Dec  | Home card          | Too hard to tell what state the lap is in                                                                                                                   | State is spread over the button ("Lap → Inhale"), a small "Rest 3 · lap 9" and an alert line; the button names the _next_ state larger than the current one                                                        | M1-3                                                              |
| F5  | 6 Dec  | Entries            | Mark sessions or data points as bad data: out of metrics, still counted as sessions and searchable                                                          | No tags or exclusion anywhere in the model                                                                                                                                                                         | M5-1                                                              |
| F6  | 6 Dec  | Overview           | Right kind of chart, wrong data: want number of runs over time at several grains, and trends in average duration with spread or raw points                  | Overview charts average run length per day                                                                                                                                                                         | M5-2                                                              |
| F7  | 10 Dec | Run screen         | Edit laps live, mid-session; laps as markers with handles to drag                                                                                           | Same as F1d: PR 343 gives tappable live rows and Move; drag handles are new                                                                                                                                        | M0-1, M4-1                                                        |
| F8  | 13 Dec | Card vs run screen | You prefer the home card to the run screen; the run screen should be "100x better"                                                                          | Run screen spends its space on a lap table that starts at lap 1, so the current lap is off screen by lap 10 (my reading of your screenshot)                                                                        | M1-4, M3                                                          |
| F9  | 13 Dec | Home card          | A visual timeline of the "super-lap"                                                                                                                        | No timeline view exists. A super-lap is one Inhale → Hold → Rest cycle (Q1)                                                                                                                                        | M3-1, M6-1                                                        |
| F10 | 15 Dec | Lock screen, card  | Live Activity is slow to react, the app too; be optimistic, then ease the clock towards the true time                                                       | Not yet measured; the two screenshots show the Live Activity and the card 14 s apart on the same lap                                                                                                               | M2                                                                |
| F11 | 22 Dec | Home card          | The coloured horizontal bar growing with time, plus an accumulating column or histogram above it                                                            | Same timeline as F9, plus per-lap-type running totals                                                                                                                                                              | M3-1, M3-2                                                        |
| F12 | 28 Dec | Home card          | "Caffeinate": keep the screen on while a timer runs                                                                                                         | The app never sets the idle timer off                                                                                                                                                                              | M1-7                                                              |
| F13 | 28 Dec | Home card          | Treat bowls as a lap type; auto-end closes a very long stretch as a new bowl; restart same bowl or new bowl                                                 | No level above the lap, no auto-end                                                                                                                                                                                | M6-1                                                              |
| F14 | 28 Dec | Home card          | Make it like a rhythm game: up and down for how hard you're pulling                                                                                         | New idea, no data for intensity today                                                                                                                                                                              | M7-2                                                              |
| F15 | 29 Dec | Chat               | Show the live sum of each lap type, Inhale above all; your target is about 2:00 of total Inhale time per bowl                                               | Nothing sums a lap type during a run, and there are no targets. Covered by M3-2 (the sums) and M6-2 (the target)                                                                                                   | M3-2, M6-2                                                        |
| F16 | 29 Dec | TestFlight 0.4.8   | "The first lap handling with the new hold mechanics needs work"                                                                                             | A run started with Start sat in Inhale until the first press, so Inhale 1 counted the wait (1:04 in the screenshot). Fixed in 0.4.9: the pad is on the idle screen and the first press starts the run              | PR 1 follow-up (https://github.com/Richard-Lynch/quickr/pull/431) |
| F17 | 29 Dec | TestFlight 0.4.8   | "There is also no exhale?"                                                                                                                                  | The Smoke timer has three lap types, so the left slide has nothing to reach. 0.4.9's pad hint says a fourth type gets it. Adding Exhale today makes skipped stages zero-length laps, until a lap can name its type | M6-3, M7                                                          |
| F18 | 29 Dec | TestFlight 0.4.8   | Live edit the lap rows: a "fake lap" from a mis-click, or one lap split over two by accident; handle deletes, time reallocation and moving the event points | Added at filing. The same ask as F1d, F1e and F7                                                                                                                                                                   | M0-1, M1-6, M4-1                                                  |
| F19 | 29 Dec | TestFlight 0.4.8   | The pad as a huge circle that shrinks around where you press and sets how far you can move before a swap, in any direction, sized by how fast you move      | Added at filing. A design idea for the shipped pad                                                                                                                                                                 | M7-3                                                              |
| F20 | 29 Dec | TestFlight 0.4.8   | The super-lap count somewhere very visible, but designed into the layout, not bolted on                                                                     | Added at filing. The count of cycles; the run screen's layout as a whole                                                                                                                                           | M6-1, M3-3                                                        |
| F21 | 29 Dec | TestFlight 0.4.8   | A feedback button for when there is no screenshot to take, only an idea; maybe a chat back and forth                                                        | Added at filing. Not a run-screen item; filed as a new child, M9-1                                                                                                                                                 | M9-1                                                              |
| C1  | 21 Oct | Crash              | "Crashed while in the background"                                                                                                                           | `BackgroundRefresh.register` actor-isolation trap on build 0.1.0 (20261021.194105). This is the BGTask crash already found and fixed in the next build                                                             | M0-3                                                              |

## 3. Epic

**Title:** trackR's run screen is the best place to run, review and fix a timed session

**Goal:** during a run you stay on the run screen because it shows the state at
a glance, reacts instantly and lets you fix a lap by dragging it; afterwards
the stats answer "how often and is it changing", without bad sessions skewing them.

**Done when**

- [ ] Every F-item above is shipped, or closed with a recorded reason
- [ ] The run screen shows the current lap's state, a timeline and the controls without scrolling
- [ ] A tap changes the app's clock within one frame and the Live Activity within a measured, agreed budget
- [ ] Any boundary can be moved live, by drag
- [ ] A whole cycle can be recorded with one press, hold, slide and lift
- [ ] During a run you can see each lap type's total so far against its target (Inhale: 2:00 a bowl)
- [ ] Everything above ships on iOS first, then on the PWA to full parity (M8)
- [ ] A session marked as bad data is left out of timing metrics and still counted as a session
- [ ] Each feedback item in the inbox has a status and an issue URL

**Must not:** lose or silently change a recorded entry; break old clients
without an API-level bump (`client-versions` skill).

## 4. Milestones

Sizes: S is under a day, M is 1 to 3 days, L is a spec and a large share of PR 2.
Milestone numbers are IDs, not the order: which PR carries each item is in section 5.
M1 to M7 are iOS; shared data and wire changes land on the server with them; the PWA follows in M8.

### M0: land what is already built, and clear the inbox

| ID                                                      | Issue (draft title)                                                 | From    | What is actually going on                                                                                                                                                                                                 | Suggestion                                                                          | Size |
| ------------------------------------------------------- | ------------------------------------------------------------------- | ------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------- | ---- |
| M0-1 https://github.com/Richard-Lynch/quickr/issues/434 | Merge lap-move Phase B (move lap and pause boundaries, api_level 3) | F1d, F7 | PR 343 has been open since 29 Nov with B1 to B4 and B8 merged into its branch; the iOS UI (PR 344) and the PWA UI (`b/b6-pwa-move-ui`) are still open against it. It predates the iOS 27 ratchet and the feedback release | Rebase, finish B5 and B6, review, merge, release. Biggest win per hour in this plan | M    |
| M0-2 https://github.com/Richard-Lynch/quickr/issues/435 | Triage the feedback inbox                                           | all     | 15 items, none linked to issues                                                                                                                                                                                           | Once issues exist: set status and issue URL on each through the REST API or MCP     | S    |
| M0-3 https://github.com/Richard-Lynch/quickr/issues/436 | Close C1 and issue 21                                               | C1      | C1 is fixed; issue 21 (poll TestFlight into issues) is superseded by the feedback inbox                                                                                                                                   | Mark C1 done; close 21 with a pointer to issue 377                                  | S    |

### M1: quick wins on the run screen and the home card

| ID                                                      | Issue (draft title)                                                          | From | Suggestion                                                                                                                                                           | Size |
| ------------------------------------------------------- | ---------------------------------------------------------------------------- | ---- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---- |
| M1-1 https://github.com/Richard-Lynch/quickr/issues/437 | Run screen: the current lap is the big clock, the total the small one        | F1f  | Swap the two; follows on from issue 294                                                                                                                              | S    |
| M1-2 https://github.com/Richard-Lynch/quickr/issues/438 | Active card: lap and total as two aligned rows (label column, number column) | F3   | Small layout change on the iOS card                                                                                                                                  | S    |
| M1-3 https://github.com/Richard-Lynch/quickr/issues/439 | Show the lap's state unmistakably (card, run screen, Live Activity)          | F4   | Current lap type as a coloured name beside the clock, in that lap type's colour; the button stays "Lap → next" but smaller than the state. Needs a short design pass | M    |
| M1-4 https://github.com/Richard-Lynch/quickr/issues/440 | Live lap table: newest lap first, current lap always visible                 | F8   | Reverse the order or pin the open row                                                                                                                                | S    |
| M1-5 https://github.com/Richard-Lynch/quickr/issues/441 | Home: search and Topics header stay near the top when runs are active        | F2   | Move search above Active now, or collapse Due now when empty                                                                                                         | S    |
| M1-6 https://github.com/Richard-Lynch/quickr/issues/442 | Swipe to remove a lap row                                                    | F1e  | Entry detail first; live rows after M0-1 (the live table has no row actions today by spec)                                                                           | S    |
| M1-7 https://github.com/Richard-Lynch/quickr/issues/443 | Keep the screen awake while a run is open on screen                          | F12  | `isIdleTimerDisabled` while a run is running and the app is frontmost, with a setting, default on                                                                    | S    |

### M2: instant response

| ID                                                      | Issue (draft title)                                           | From | Suggestion                                                                                      | Size |
| ------------------------------------------------------- | ------------------------------------------------------------- | ---- | ----------------------------------------------------------------------------------------------- | ---- |
| M2-1 https://github.com/Richard-Lynch/quickr/issues/444 | Measure tap-to-pixel delay: app, card, Live Activity, widget  | F10  | Instrument first; the cause isn't known and the fix depends on it                               | S    |
| M2-2 https://github.com/Richard-Lynch/quickr/issues/445 | Optimistic taps everywhere in the app                         | F10  | The clock and state change on touch-down from the local fold; the server's answer only corrects | M    |
| M2-3 https://github.com/Richard-Lynch/quickr/issues/446 | Live Activity: update locally on the tap, push only confirms  | F10  | The intent updates the activity before any network call                                         | M    |
| M2-4 https://github.com/Richard-Lynch/quickr/issues/447 | Ease the shown clock towards the true time after a correction | F10  | Small steps, never a jump or a backwards tick; only if M2-1 shows visible drift                 | S    |

### M3: the run timeline (read-only)

| ID                                                      | Issue (draft title)                                                      | From          | Suggestion                                                                                                                                                                                                                                                                             | Size |
| ------------------------------------------------------- | ------------------------------------------------------------------------ | ------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---- |
| M3-1 https://github.com/Richard-Lynch/quickr/issues/448 | A horizontal timeline bar of the run, coloured by lap type, growing live | F9, F11, F8   | One shared component: run screen, home card (compact), entry detail, later the Live Activity. Spec first (zoom, long runs, pauses, accessibility)                                                                                                                                      | L    |
| M3-2 https://github.com/Richard-Lynch/quickr/issues/449 | Running totals per lap type, live                                        | F11, F1a, F15 | The live sum of each lap type (Inhale, Hold, Rest) on the run screen and the home card, each against its target: Inhale 2:00. In PR 1 the target is kept on the iPhone and counted per run, because bowls don't exist yet. The stacked columns above the timeline bar follow with M3-1 | M    |
| M3-3 https://github.com/Richard-Lynch/quickr/issues/450 | Rebuild the run screen around the timeline                               | F8            | Clock, state, timeline, controls above the fold; table below                                                                                                                                                                                                                           | M    |

### M4: edit on the timeline

| ID                                                      | Issue (draft title)                                                      | From    | Suggestion                                                                                                 | Size |
| ------------------------------------------------------- | ------------------------------------------------------------------------ | ------- | ---------------------------------------------------------------------------------------------------------- | ---- |
| M4-1 https://github.com/Richard-Lynch/quickr/issues/451 | Drag any boundary on the timeline, start and end included, live or after | F1d, F7 | Handles on M3-1 calling M0-1's move; start and end need a spec decision (move covers laps and pauses only) | L    |
| M4-2 https://github.com/Richard-Lynch/quickr/issues/452 | Time markers: a mark on the timeline that isn't a lap                    | F1c     | New event kind, so a wire change and an API-level bump                                                     | L    |

### M5: stats you can trust

| ID                                                      | Issue (draft title)                                                        | From | Suggestion                                                                                                                        | Size |
| ------------------------------------------------------- | -------------------------------------------------------------------------- | ---- | --------------------------------------------------------------------------------------------------------------------------------- | ---- |
| M5-1 https://github.com/Richard-Lynch/quickr/issues/453 | Tag a session or a lap as bad data: out of timing metrics, still a session | F5   | Start with one built-in "exclude from metrics" flag per entry and per lap; free tags later. Spec needed for stats, search and MCP | L    |
| M5-2 https://github.com/Richard-Lynch/quickr/issues/454 | Overview: runs per day, week and month, and a duration trend with spread   | F6   | Count chart with a grain switch; trend as points plus a band. Builds on stats v3                                                  | M    |

### M6: structure above the lap

| ID                                                      | Issue (draft title)                                                            | From     | Suggestion                                                                                                                                                                                                                                                                          | Size |
| ------------------------------------------------------- | ------------------------------------------------------------------------------ | -------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---- |
| M6-1 https://github.com/Richard-Lynch/quickr/issues/455 | Cycles and bowls: group laps into cycles, and cycles into bowls, with auto-end | F13, F9  | A cycle (your "super-lap") is one Inhale → Hold → Rest round: derive it from the lap types and show it on the timeline (M3-1). A bowl is the level above; the spec decides whether it is a lap type or a group, what ends one automatically, and "same bowl or new bowl" on restart | L    |
| M6-2 https://github.com/Richard-Lynch/quickr/issues/456 | Targets and budgets per lap type, per bowl                                     | F1a, F15 | Your target: about 2:00 of total Inhale time per bowl. PR 1 ships it as an on-device target per run (M3-2); here it moves onto the timer, so it syncs, and is counted per bowl once M6-1 exists                                                                                     | M    |
| M6-3 https://github.com/Richard-Lynch/quickr/issues/457 | A lap can name its type                                                        | F1b, Q3  | Today a lap can't say which type it is: types rotate in the timer's order. The hold pad needs this so a skipped stage records nothing (section 5). A wire change                                                                                                                    | M    |

### M7: the hold pad (top priority) and the rhythm view

The gesture, from your answer to Q3. One press records a whole cycle:

| Stage  | Gesture                                  | Notes                                                                |
| ------ | ---------------------------------------- | -------------------------------------------------------------------- |
| Inhale | Press and hold the pad                   | Starts the run if none is open                                       |
| Hold   | Keep holding, slide to the "Hold" zone   | Optional: you can go straight to Exhale or Rest                      |
| Exhale | Keep holding, slide to the "Exhale" zone | Optional. Smoke has no Exhale lap type today, so the topic gains one |
| Rest   | Lift the finger                          | Works from any stage                                                 |

| ID                                                      | Issue (draft title)                                                  | From    | Suggestion                                                                                                                                                                                                                                                                    | Size |
| ------------------------------------------------------- | -------------------------------------------------------------------- | ------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---- |
| M7-1 https://github.com/Richard-Lynch/quickr/issues/458 | Prototype the hold pad: press, slide to Hold or Exhale, lift to Rest | F1b, Q3 | On the run screen, writing real laps through the existing lap events (no wire change), with the limits in section 5. Try zone layouts, flicks against slides, haptics on each stage, and what an accidental lift costs. You try it on TestFlight before anything is specified | M    |
| M7-3 https://github.com/Richard-Lynch/quickr/issues/459 | Ship the hold pad as a run-screen input mode                         | F1b, Q3 | Spec from what the prototype taught: which topics get it (lap types mapped to stages), tap mode stays available, VoiceOver alternative, an undo for a slipped finger. Uses M6-3, so a skipped stage records nothing                                                           | L    |
| M7-2 https://github.com/Richard-Lynch/quickr/issues/460 | Rhythm-game view: a live track of how hard you're pulling            | F14     | Needs an intensity input that doesn't exist; the pad's finger position or pressure may supply it. Prototype after M7-3 and M3                                                                                                                                                 | L    |

### M8: PWA backfill to full parity

| ID                                                      | Issue (draft title)                                         | From | Suggestion                                                                                     | Size |
| ------------------------------------------------------- | ----------------------------------------------------------- | ---- | ---------------------------------------------------------------------------------------------- | ---- |
| M8-1 https://github.com/Richard-Lynch/quickr/issues/461 | PWA: quick wins and instant response (M1, M2)               | Q4   | Port once the iOS versions have settled; keep-awake uses the Screen Wake Lock API              | M    |
| M8-2 https://github.com/Richard-Lynch/quickr/issues/462 | PWA: timeline, drag editing, markers (M3, M4)               | Q4   | Includes the already-started move UI (`b/b6-pwa-move-ui`) if M0-1 ships without it             | L    |
| M8-3 https://github.com/Richard-Lynch/quickr/issues/463 | PWA: stats, bad-data flags, cycles, bowls, targets (M5, M6) | Q4   | The server side lands with the iOS milestones; this is the UI                                  | L    |
| M8-4 https://github.com/Richard-Lynch/quickr/issues/464 | PWA: the hold pad (M7)                                      | Q4   | Pointer events; check it on iOS Safari, where long presses trigger text selection and callouts | M    |

### M9: added at filing

| ID                                                      | Issue (draft title)                                     | From | Suggestion                                                                                        | Size |
| ------------------------------------------------------- | ------------------------------------------------------- | ---- | ------------------------------------------------------------------------------------------------- | ---- |
| M9-1 https://github.com/Richard-Lynch/quickr/issues/465 | Send feedback from inside the app, without a screenshot | F21  | A feedback button that sends a text note into the same inbox; the chat is a decision for the spec | M    |

## 5. Delivery: two iOS PRs, then the PWA

You asked for at most a couple of iOS PRs, to cut repeated test runs (Q5). So
the iOS work lands in two PRs, and the PWA follows.

| PR    | What it is                                                             | Wire change             | State                                                                                                                       |
| ----- | ---------------------------------------------------------------------- | ----------------------- | --------------------------------------------------------------------------------------------------------------------------- |
| PR 1  | Basic fixes, live sums with a target, the hold pad prototype. iOS only | None, no API-level bump | Merged: https://github.com/Richard-Lynch/quickr/pull/427 and its follow-up https://github.com/Richard-Lynch/quickr/pull/431 |
| PR 2  | Everything else for iOS, with its server side                          | One API-level bump      | Not started                                                                                                                 |
| After | PWA backfill (M8)                                                      | None beyond PR 2's      | Not started                                                                                                                 |

### Which PR carries each item

| ID           | Item                                                                                                     | PR    |
| ------------ | -------------------------------------------------------------------------------------------------------- | ----- |
| M0-1         | Lap-move Phase B (PR 343), folded in                                                                     | PR 2  |
| M0-2         | Triage the feedback inbox                                                                                | No PR |
| M0-3         | Close C1 and issue 21                                                                                    | No PR |
| M1-1         | Current lap as the big clock                                                                             | PR 1  |
| M1-2         | Card: lap and total as two aligned rows                                                                  | PR 1  |
| M1-3         | Show the lap's state unmistakably                                                                        | PR 2  |
| M1-4         | Newest lap first                                                                                         | PR 1  |
| M1-5         | Home: search stays near the top                                                                          | PR 2  |
| M1-6         | Swipe to remove a lap row                                                                                | PR 2  |
| M1-7         | Keep the screen awake                                                                                    | PR 1  |
| M2-1 to M2-4 | Instant response                                                                                         | PR 2  |
| M3-1         | Timeline bar                                                                                             | PR 2  |
| M3-2         | Live sums per lap type, run screen and home card, with an on-device target (Inhale 2:00) counted per run | PR 1  |
| M3-3         | Run screen rebuilt around the timeline                                                                   | PR 2  |
| M4-1, M4-2   | Drag editing, time markers                                                                               | PR 2  |
| M5-1, M5-2   | Bad-data flag, Overview charts                                                                           | PR 2  |
| M6-1         | Cycles and bowls, auto-end                                                                               | PR 2  |
| M6-2         | Targets stored on the timer, counted per bowl                                                            | PR 2  |
| M6-3         | A lap can name its type                                                                                  | PR 2  |
| M7-1         | Hold pad prototype                                                                                       | PR 1  |
| M7-3         | Hold pad shipped as an input mode                                                                        | PR 2  |
| M7-2         | Rhythm-game view                                                                                         | PR 2  |
| M8-1 to M8-4 | PWA backfill                                                                                             | After |

### The hold pad's limits in PR 1

Found in the code: a lap event can't name its type. The types rotate in the
timer's order (Inhale, then Hold, then Rest, then Inhale again). So:

- The pad maps **press** to the timer's first lap type, **slides** to the
  middle types, and **lift** to the last.
- Going straight from Inhale to Rest still passes through Hold, so it records
  a **Hold lap of zero length**. Today's double tap already records Holds of
  0:01, so this is no worse, but those laps count in Hold's stats until M6-3.
- The **Exhale** stage needs an Exhale lap type added to the topic in the
  builder (Inhale, Hold, Exhale, Rest). Until then the pad has no Exhale zone.

### Risks of PR 2

- **It is very large for one PR:** lap-move Phase B, the timeline, drag
  editing, stats, bowls, instant response and the shipped hold pad together. A
  PR of that size is hard to review well, and one failing part holds up the
  rest. You chose few PRs to cut repeated test runs; this is the cost.
- **Its wire changes land as one API level:** time markers (M4-2), the
  bad-data flag (M5-1), bowls (M6-1) and typed laps (M6-3), on top of
  lap-move's move event (M0-1). One bump, not four.
- The trackR rename epic (issue 391) stays deferred until this epic's iOS work
  has shipped (Q2).

## 6. Decisions (2026-12-29)

- **Q1, super-lap:** one Inhale → Hold → Rest cycle.
- **Q2, order against the rename epic:** quick wins and the full feedback epic first; the rename is deferred.
- **Q3, experiments:** the press-and-hold pad is one of the highest priorities, with held slides for the stages: Inhale (press and hold), Hold (slide, optional), Exhale (slide, optional), Rest (lift, from any stage). The rhythm view stays in the epic, last (my placement; you didn't rule on it).
- **Q4, PWA:** everything is built to full parity; this epic ships fully on iOS first, then is backfilled to the PWA.
- **Q5, delivery (2026-12-29):** at most two iOS PRs; basics, hold pad and sums first.

## 7. Filed issues (2026-12-30)

Epic: https://github.com/Richard-Lynch/quickr/issues/433. Every issue below is a sub-issue of it. State is as filed; GitHub is the
live record.

| ID   | Issue                                              | State when filed         |
| ---- | -------------------------------------------------- | ------------------------ |
| M0-1 | https://github.com/Richard-Lynch/quickr/issues/434 | open                     |
| M0-2 | https://github.com/Richard-Lynch/quickr/issues/435 | closed (shipped or done) |
| M0-3 | https://github.com/Richard-Lynch/quickr/issues/436 | closed (shipped or done) |
| M1-1 | https://github.com/Richard-Lynch/quickr/issues/437 | closed (shipped or done) |
| M1-2 | https://github.com/Richard-Lynch/quickr/issues/438 | closed (shipped or done) |
| M1-3 | https://github.com/Richard-Lynch/quickr/issues/439 | open                     |
| M1-4 | https://github.com/Richard-Lynch/quickr/issues/440 | closed (shipped or done) |
| M1-5 | https://github.com/Richard-Lynch/quickr/issues/441 | open                     |
| M1-6 | https://github.com/Richard-Lynch/quickr/issues/442 | open                     |
| M1-7 | https://github.com/Richard-Lynch/quickr/issues/443 | closed (shipped or done) |
| M2-1 | https://github.com/Richard-Lynch/quickr/issues/444 | open                     |
| M2-2 | https://github.com/Richard-Lynch/quickr/issues/445 | open                     |
| M2-3 | https://github.com/Richard-Lynch/quickr/issues/446 | open                     |
| M2-4 | https://github.com/Richard-Lynch/quickr/issues/447 | open                     |
| M3-1 | https://github.com/Richard-Lynch/quickr/issues/448 | open                     |
| M3-2 | https://github.com/Richard-Lynch/quickr/issues/449 | closed (shipped or done) |
| M3-3 | https://github.com/Richard-Lynch/quickr/issues/450 | open                     |
| M4-1 | https://github.com/Richard-Lynch/quickr/issues/451 | open                     |
| M4-2 | https://github.com/Richard-Lynch/quickr/issues/452 | open                     |
| M5-1 | https://github.com/Richard-Lynch/quickr/issues/453 | open                     |
| M5-2 | https://github.com/Richard-Lynch/quickr/issues/454 | open                     |
| M6-1 | https://github.com/Richard-Lynch/quickr/issues/455 | open                     |
| M6-2 | https://github.com/Richard-Lynch/quickr/issues/456 | open                     |
| M6-3 | https://github.com/Richard-Lynch/quickr/issues/457 | open                     |
| M7-1 | https://github.com/Richard-Lynch/quickr/issues/458 | closed (shipped or done) |
| M7-3 | https://github.com/Richard-Lynch/quickr/issues/459 | open                     |
| M7-2 | https://github.com/Richard-Lynch/quickr/issues/460 | open                     |
| M8-1 | https://github.com/Richard-Lynch/quickr/issues/461 | open                     |
| M8-2 | https://github.com/Richard-Lynch/quickr/issues/462 | open                     |
| M8-3 | https://github.com/Richard-Lynch/quickr/issues/463 | open                     |
| M8-4 | https://github.com/Richard-Lynch/quickr/issues/464 | open                     |
| M9-1 | https://github.com/Richard-Lynch/quickr/issues/465 | open                     |

Related tracked work, linked and not duplicated:

- https://github.com/Richard-Lynch/quickr/pull/343 and https://github.com/Richard-Lynch/quickr/pull/344: lap-move Phase B, which is M0-1.
- https://github.com/Richard-Lynch/quickr/pull/427 and https://github.com/Richard-Lynch/quickr/pull/431: PR 1 and its follow-up, which shipped M1-1, M1-2, M1-4, M1-7, M3-2 and M7-1.
- https://github.com/Richard-Lynch/quickr/issues/21: closed, superseded by https://github.com/Richard-Lynch/quickr/issues/377 (M0-3).
- https://github.com/Richard-Lynch/quickr/issues/391: the rename epic, deferred behind this one.
- https://github.com/Richard-Lynch/quickr/issues/429 (iOS CI speed) and https://github.com/Richard-Lynch/quickr/issues/428 (three failing UI tests): separate, not part of this epic.
