# Branch-review fixes (#339): evidence

Simulator: a clone of `quickR iOS-26-0` (iPhone 17, iOS 26.0), Debug build of this branch.

## P2-1: a primary button that reads only the environment

The theme spike now has `SpikePrimary`: a view with no stored inputs and no `.qr` reads, whose `PrimaryButton` takes its fill from `\.topicTheme` alone (the `@Entry` default, as on Home's empty states, Stats' retries and ServerForm). `ThemeSpikeUITests` samples its capsule before and after a theme change, against `theme-vectors.json`.

- **Isolated:** `SpikePrimary` counts its body's runs in its accessibility value, and the test asserts the count is the same before and after the change. So the repaint can't come from the parent re-running the button's view.
- **Before any fix, it passed:** 4 of 4 (and again with the body-run check). The button repainted from Cobalt to Signal in place, on a navigation level that existed before the change, light and dark. So the suspected bug doesn't reproduce. The default's `TopicTheme.default` read happens while SwiftUI evaluates the button style's body, which Observation tracks. No production change is made; the spike element stays as a regression guard.
- `spike-primary-light-dark.png`: light before (Cobalt), light after (Signal), then dark before and after. The "Primary" capsule follows the accent tiles.
