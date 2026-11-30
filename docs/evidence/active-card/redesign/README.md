# Active-now card: the top-down redesign

The home "Active now" card on iOS and the PWA, before (main 948d4d4a) and after this branch.
The spec is `docs/specs/active-surfaces.md` §3.2, §6.2 and §7.

## Screenshots

- **iOS:** `ios-{before,after}-{running,paused,typed}-{light,dark,xxxl}.png`. These are
  `ActiveCardUITests.testActiveCardScreenshots` attachments: Morning (blue, steps) running and
  then paused, and TikTok (laps typed Run and Rest, Run with an alert 5 s in) running. "xxxl" is
  `UICTContentSizeCategoryAccessibilityXXXL`. The "before" shots came from the same test with
  main's `ActiveTopicCard.swift` swapped in.
- **PWA:** `pwa-{before,after}-{running,paused,typed}-{light,dark,large-text}.png`, taken with
  `../scripts/pwa-redesign-shots.mjs`: headless system Chrome on a fresh profile, a vite dev
  server on localhost, only `/api/v1/` faked with `src/test/fakeRunServer.ts`, 390 px wide.
  "large-text" sets the root font to 175%.
- **Transition (the "jiggle"):**
  - `ios-after-transition.gif`: `ActiveCardUITests.testTransitionFrames`, Pause then Resume,
    with a frame about every 80 ms.
  - `pwa-after-transition.gif`: the same in the PWA, with a frame about every 60 ms.

  Both show the widths overshooting and then settling.

## Measured widths

From the PWA script at 390 px:

| State   | Lap | Stop | Pause/Resume | Ratio     |
| ------- | --- | ---- | ------------ | --------- |
| Running | 185 | 62   | 62           | 3 : 1 : 1 |
| Paused  | 62  | 123  | 123          | 1 : 2 : 2 |

All three are 56 px tall. At large text they stack at 276 px wide each.

## Test runs

| Run                                                                                        | Evidence                                        | Result                  | Load at start / end |
| ------------------------------------------------------------------------------------------ | ----------------------------------------------- | ----------------------- | ------------------- |
| iOS targeted UI (`ActiveCardUITests`, `HomeTests`, `TileUITests`, `RunUITests`), own clone | `../xcresults/redesign-targeted-ui.*.json`      | 38 / 38 passed          | 48.67 / 14.89       |
| iOS mutation: running Lap weight 3 → 2, `testTheButtonRowFollowsTheRunState`               | `../xcresults/redesign-mutation-weights.*.json` | 1 failed (caught)       | 8.13 / 26.62        |
| PWA mutation: running `grow-3` → `grow-2`                                                  | vitest `ActiveTopicCard.test.tsx`               | 1 of 25 failed (caught) | n/a                 |

### After the Codex fixes and the rebase on main c22dbc6b

All runs on my own clone, `xcresults/redesign-<run>.*.json`:

- `after-targeted-5`, before the rebase (`ActiveCardUITests`, `HomeTests`, `TileUITests`,
  `RunUITests`): 37 / 38. The one failure was the VoiceOver-order assertion matching the wrong
  element. It was fixed in the assertion: the order was already summary, Lap, Stop, Pause, "…".
- `rebased-targeted` (`ActiveCardUITests`, `TileUITests`, `RunUITests`): 27 / 29.
  `ActiveCardUITests` passed 6 / 6. The two failures:
  - `TileUITests.testResumingCardHasNoControlsUntilTheAck` fails at the debug pull, before it
    reaches the card. It fails on main's code too (`main-baseline`): issue #355.
  - `RunUITests.testLapEarlierSheetAppearances` fails on a context-menu tap in the run screen.
    It passed 3 / 3 iterations on this branch (`lapearlier-x3`), and on main.
