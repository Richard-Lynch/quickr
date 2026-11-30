# Edit times at large text (#350): evidence

At accessibility text sizes the Edit times fields cut the time being edited: iOS at
AccessibilityXXXL showed `2026-11-2…`, and the PWA's `datetime-local` at a 175% root font showed
`29/11/20…` (in a segment's card, `29/11/2C`, with no time at all).

## The fix

- **iOS** (`TimingEditorSheet.timeField`): at accessibility sizes the date gets a smaller line of
  its own (`<id>.date`, `yyyy-mm-dd`, mono caption) and the field (`<id>`, the same identifier as
  before) holds the time of day `hh:mm:ss`, which the steppers move and which is adjustable for
  VoiceOver. Both edit the same draft text through `TimingEditClock.split` / `joined`. Below the
  accessibility sizes nothing changes.
- **PWA** (`TimingEditor`'s `TimeInput`): where a field is under 16rem (the width a
  `datetime-local` with seconds needs), a date input and a time-of-day input (`step=1`) on lines
  of their own replace it, by a container query; the hidden one is `display: none`, so out of the
  tab order and the accessibility tree. A segment's or pause's card under 19rem gives its times
  the card's whole width (a pause's start goes under the remove button). They share the field's
  hint or error. `splitLocal` / `joinLocal` map the two values onto the one draft value. At the
  default size the sheet is pixel-identical (below).
- Stepper behaviour, labels and every existing accessibility identifier from #351 are unchanged.

## Screenshots

- `ios/ios-{before,after}-sheet{,-from-row}-{light,dark,xxxl}.png`. "After" are attachments of
  `EditTimesShotsUITests` on this branch. "Before" are #351's `ios-after-*` shots
  (`docs/evidence/edit-times/ios/`), taken from the code that is main now: this sheet hasn't
  changed on main since.
- `pwa/pwa-{before,after}-{sheet,sheet-from-row,dress-card,pause-card}-{light,dark,large-text-light,large-text-dark}.png`
  from `scripts/pwa-large-text-shots.mjs` (headless system Chrome, fresh profile, 390 px, Vite on
  127.0.0.1, only `/api/v1/` faked; "before" with this branch's `frontend/src` stashed). The
  default-size before/after pairs (`light`, `dark`, all four shots) are byte-identical (`cmp`).
  The script's log, at 175%: `date 11.4rem 2026-11-29 | time 11.4rem 07:00:00` for Started, and
  Dress −10 s `time 07:09:00 -> 07:08:50`.

## Tests

See the PR description for the counts and commands.
