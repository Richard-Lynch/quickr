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

Real widgets and a real Live Activity under a stored theme are TU's evidence (§7.3 TU).
