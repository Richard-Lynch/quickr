**Two P1 findings and one P2. No P0.**

**I1 — P1 · `ios/App/Runs/HoldPad.swift:155`**  
A press on an existing run can accidentally start a new run. Every initial press passes `starts: true`, including when the pad is displaying an open run. If another device stops that run before the queued task reads the store, `latest` is nil and the press starts a replacement. A failed store read also takes this path because of `try?`. Only permit starting when the press originated on an idle pad, and abort on a store read error.

**I2 — P1 · `ios/App/Runs/HoldPad.swift:154–162`**  
The task chain orders the writes but doesn't bind them to the same run. If run A ends and run B opens on another device while the finger is down, lifting can advance B to its last lap type. Similarly, a failed or cooled-down start returns nil, but the pad ignores that result and can advance a run that appears subsequently. Capture the displayed run ID or the successful `RunStartResult.runId` for each gesture, resolve subsequent stages through `localRun(id:)` (which respects aliases), and abandon the gesture's writes if starting failed or the resolved run is no longer eligible.

**I3 — P2 · `ios/App/Runs/HoldPad.swift:107`**  
`.allowsDirectInteraction` exposes a zero-distance drag gesture to VoiceOver touch passthrough. A user exploring the screen can inadvertently start a run and record laps. The separate Start and Lap buttons don't prevent this. Restore `.accessibilityHidden(true)` for VoiceOver, or use `.accessibilityDirectTouch(true, options: .requiresActivation)` to require deliberate activation before passing touches through. [Apple’s documentation](https://developer.apple.com/documentation/swiftui/accessibilitydirecttouchoptions/requiresactivation) describes this safeguard.

I found no additional bug in early-lift ordering, idle-to-open view identity, scroll re-enablement, or the header/body ticker split. Reviewed statically against `origin/main`, without running builds or tests.
