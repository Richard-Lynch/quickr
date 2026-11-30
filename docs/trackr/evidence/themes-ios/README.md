# TI themes-ios: evidence

Simulator: a clone of `quickR iOS-26-0` (iPhone 17, iOS 26.0), Debug build of this branch.

## Spike gate (themes.md §7.3)

`ThemeSpikeUITests` (`-QuickrThemeSpike`): 4 of 4 passed. In light and dark, a theme change repaints the paper, accent and `TopicTheme.default` tiles in place. The pixel samples match `theme-vectors.json` within ±3 per channel. The `@State` counter and the pushed navigation level survive the change. The widget gallery (`-QuickrWidgetGallery home` and `la`, `-QuickrTheme signal`) draws the theme's paper. Option D wasn't needed.

- `spike-light-dark.png`: the spike in four frames: light before (Cobalt), light after (Signal), then dark before and after.

## Screens

`-QuickrTheme <id>` with `-QuickrDemoStore` (home) or the UI-test server's Morning (`quickr://t/morning/run`), light and dark:

- `home-{cobalt,pine,signal}-{light,dark}.png`
- `run-{cobalt,pine,signal}-{light,dark}.png`
- `widgets-home-pine-{light,dark}.png`, `widgets-la-pine-{light,dark}.png`: the in-app widget and Live Activity gallery in Pine.

## The widget extension

- `widget-extension-home.png`: a **real** Home Screen widget, rendered by the widget extension (`MediaCaptureUITests.testLogFromAWidget`, which passed). It's drawn in Cobalt: the ✓ chip is blue (sampled at about `#3759e1`, after the system's widget treatment) and the background is cool paper. The extension's `Colors.xcassets` no longer has `accent` or `paper`, so these colours could only come from the namespaced `cobalt/…` sets. That proves the namespaced names resolve out of process.
- Nothing stores a theme yet (the picker is TU's), so the extension renders the default. A non-default stored theme in a real widget and a real Live Activity are TU's evidence (§7.3 TU).
