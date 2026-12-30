# Spec: app themes and app icons (trackR, #339)

**Status:** accepted (revision 3, 2026-11-30: the user's decisions in §8). **Issue:** #339 (rename to trackR, new palette, new icon), with the #294 addendum ("bigger, chunkier UX": bolder colours that still pass WCAG AA). **Applies to:** the iOS app (app, widgets, Live Activity), the PWA, and the shared build tooling. **No server, API, MCP or `api_level` change.** **Companion specs:** [appearance.md](appearance.md) (the per-topic colours, which this spec leaves unchanged), [client-versions.md](client-versions.md) (the `shared/` file pattern this spec follows).

**Normative language.** **MUST**, **MUST NOT**, **SHOULD** and **MAY** follow RFC 2119. **[ios]**, **[pwa]** and **[tools]** mark who implements a rule.

## Purpose

The user's decisions (2026-11-30):

- The app is renamed **trackR** (visible strings only; done by the `trackr/ios`, `trackr/web` and `trackr/docs` WPs, not by this spec).
- **Themes:** an in-app theme picker on iOS and the PWA. **Cobalt** is the default, plus **at least 12 more**, chosen from 20 candidates. The final list arrives later, so the theme list is **data**: adding, removing or reordering a theme is a JSON edit plus `make themes`.
- **App icon:** an in-app icon picker with **Tally** as the default and **8** options in all (the user's final list, §8), chosen from 20 candidates. The icon list is data too.
- The per-topic colours (appearance.md §3) stay exactly as they are.
- Light, dark and "follow the system" behaviour stays as it is today: both platforms follow the system appearance, and neither has an in-app override.

## Glossary

- **Theme**: a named set of light and dark values for the 12 **theme tokens** (§2.2). Identified by a stable lowercase **theme id** (`cobalt`, `pine`, ...).
- **Shared tokens**: the colour tokens that do not change with the theme: the state colours `ok`, `warn`, `danger`, `info` (and their `-soft` washes) and the chart series `series-1` to `series-6`.
- **Topic colours**: appearance.md's twelve named topic palettes. Unchanged.
- **Icon**: a named app icon (glyph and colours), identified by a stable lowercase **icon id** (`tally`, `ring`, ...).

---

## 1. Current state

### 1.1 iOS colours

- **One catalogue of 26 brand tokens.** `ios/QuickrKit/Sources/QuickrUI/Resources/Colors.xcassets` holds 26 colour sets (`paper`, `surface`, `sunken`, `ink`, `ink-soft`, `muted`, `line`, `line-strong`, `accent`, `accent-strong`, `accent-soft`, `on-accent`, `ok`, `ok-soft`, `warn`, `warn-soft`, `danger`, `danger-soft`, `info`, `info-soft`, `series-1` to `series-6`). Each one has an any-appearance value and a dark value.
- **One accessor.** `QuickrPalette` (`QuickrUI/Tokens/Palette.swift:9-48`) exposes them as computed properties. Each one calls `token(name)`, which is `Color(name, bundle: .module)` (`:45-47`). Views reach it through `extension ShapeStyle where Self == Color { static var qr }` (`:50-53`), so call sites read `.qr.ink` or `Color.qr.paper`.
- **Call sites:** **543** `.qr.<token>` uses in **67** files across `App/`, `Widgets/` and `QuickrKit/Sources/QuickrUI` (164 of them written `Color.qr.…`). By token: `muted` 163, `ink` 84, `inkSoft` 65, `danger` 43, `accent` 40, `accentStrong` 25, `surface` 24, `sunken` 23, `paper` 21, `lineStrong` 21, `line` 16, the rest under 10 each. Count with `grep -rhoE --include='*.swift' '\.qr\.[a-zA-Z]+' ios | sort | uniq -c` (no test file uses them).
- **Two more constructors bypass `QuickrPalette`:** `TopicTheme` (`QuickrUI/Tokens/TopicTheme.swift:29-31`, and the `static let default` at `:43`) and `TopicChrome.token` (`QuickrUI/Tokens/TopicChrome.swift:48`) both call `Color(name, bundle: .module)` directly. A topic without a colour resolves to `accent`, `accent-soft` and `on-accent` (`:55`).
- **Topic colours** live in a separate catalogue, `QuickrUI/Resources/TopicColors.xcassets` (36 sets: `topic-<name>-tint|soft|on`), pinned by `TopicThemeTests` against `shared/fixtures/appearance-vectors.json`.
- **Drift test:** `QuickrDesignTests/TokenDriftTests.swift` parses every `--color-<name>: #hex;` pair in `frontend/src/index.css` (light before the `@media (prefers-color-scheme: dark)` block, dark after it), expects 26 of them, and checks that `Colors.xcassets` matches, light and dark.
- **Widgets and the Live Activity** (`ios/Widgets/`) link QuickrUI (`project.yml`, target `QuickRWidgets`) and use the same tokens: `TopicWidget.swift:107` sets `.containerBackground(for: .widget) { Color.qr.paper }`, `RunActivityWidget.swift:16` sets `.activityBackgroundTint(RunActivityTheme.background(...))`, and `RunActivityTheme` (`QuickrUI/Widgets/RunActivityViews.swift:71-82`) returns `.qr.paper` or `.qr.accentStrong` for a topic without a colour. WidgetKit archives these views and the system renders them out of process, so the colours MUST be ones the system can resolve by itself. Asset-catalogue colours are: they're archived by name, and the system picks light or dark.
- **Controls** (`Widgets/TopicControl.swift`) set no colours; the system tints them.
- **Notification Service Extension** (`NotificationService/`) links only QuickrCore and QuickrData. It has no UI and no colours.
- **App Intents UI** (`App/Intents/LogTopicIntent.swift:319`) uses the system `.accentColor` and `.secondary`. The app has no `AccentColor` asset, so that's the system blue.
- **Launch screen:** `UILaunchScreen: {}` in `project.yml`, i.e. the system background. It's static and can't follow a runtime theme.
- **Settings:** `App/Settings/SettingsView.swift` (an `.insetGrouped` list tinted `.qr.accentStrong` at `:36`). Per-device settings live in the App Group `UserDefaults` (`AppGroup.defaults`, `App/AppSettings.swift:10`; `AppSettings` keys such as `serverURL` and `liveActivities`), which the extensions can read too.
- **`Canvas` closures** that read tokens: `App/Stats/StatsCharts.swift:566` (sparkline, `.qr.accent` and `.qr.surface`). `QuickrUI/Icons/QIcon.swift:125` draws in `.white` only.

### 1.2 PWA colours

- **Tokens:** `frontend/src/index.css` `@theme` (`:12-46`) declares the same 26 `--color-*` tokens as Tailwind theme variables, so utilities such as `bg-paper`, `text-ink` and `bg-accent` exist. Dark mode redefines them on `:root` under `@media (prefers-color-scheme: dark)` (`:96-125`). There's no in-app light/dark switch.
- **Topic colours:** `src/topicColors.css` (`--topic-<name>-*`, and `[data-topic-color]` blocks) and the `@theme inline` block in `index.css` (`:89-93`) that falls back to `--color-accent`, `--color-accent-soft` and `--color-on-accent`. `src/components/ui/TopicGlyph.tsx:8-10` does the same fallback inline.
- **Charts:** `src/components/charts/chartUtils.ts:3-4` uses `var(--color-series-N)` and `var(--color-line-strong)`, so charts pick up token changes with no code change.
- **Hard-coded colours:** `text-white` on `bg-ok` and `bg-danger` in a few places (`Button.tsx:26`, `Sync.tsx:100,273`, `RunPanel.tsx:386`, `TopicTile.tsx:273,424`), and `bg-white` for the switch knob (`Switch.tsx:32`). These sit on shared tokens, so a theme doesn't affect them.
- **Browser chrome:** `index.html:7-8` has two static `<meta name="theme-color">` tags (`#f3efe6` light, `#141210` dark, by media query). The manifest (`vite.config.ts:60-98`) has `background_color` and `theme_color` set to `PAPER = '#f3efe6'` (`:35`).
- **Icons:** `public/favicon.svg` is a "q" with speed lines on `#e8590c`. `pnpm gen:icons` runs `pwa-assets-generator` (`pwa-assets.config.ts`, `ORANGE = '#e8590c'` as the maskable and Apple background) and `scripts/gen-badge.js` (the monochrome notification badge, the same glyph drawn inline). Outputs (`favicon.ico`, `pwa-*.png`, `maskable-icon-512x512.png`, `apple-touch-icon-180x180.png`, `badge-96x96.png`) are committed.
- **Local settings:** `src/lib/storage.ts` wraps `localStorage` (never throws). Every key starts with `STORAGE_PREFIX = 'quickr.'` (`:27`), and "Clear local data" removes them all. There's no CSP, so an inline boot script in `index.html` is allowed.

### 1.3 iOS app icon

`ios/scripts/icons.sh` renders `frontend/public/favicon.svg` into `ios/Resources/Assets.xcassets/AppIcon.appiconset`: three 1024 px universal PNGs. **Light:** the SVG with `rx` removed (iOS masks the corners), no alpha. **Dark:** `sed` swaps the orange fill for the dark paper `#141210` and the white stroke for the dark accent `#ff7a2e`, no alpha. **Tinted:** the background rect removed, white glyph on transparent, grayscale. `Contents.json` marks dark and tinted with `luminosity` appearances. It needs `rsvg-convert` and `magick`, and the output is committed. `project.yml` sets `ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon`. There are no alternate icons.

### 1.4 Existing generation pattern

Shared data lives in `shared/`, and each consumer gets a generated or copied file, with a freshness check in CI:

- `shared/api-level.json` → `make api-level` copies it to the backend and the PWA, and runs `ios/scripts/gen-api-level.py` (Python stdlib) to write `QuickrCore/APILevel.swift`. `--check` exits 1 when a copy is stale, and the `api level` job in `compat.yml` runs it.
- `shared/fixtures/*-vectors.json` → generated by tests (`backend/tests/vectors.py` `check_or_write`, `QUICKR_UPDATE_VECTORS=1`, `make vectors`), listed in `shared/fixtures/README.md`, and read by pytest, vitest and Swift tests. `ios.yml` runs the iOS gate when `^(ios/|shared/fixtures/|Makefile$|...)` changes (`ios.yml:58`).

This spec follows the same pattern: a hand-edited source in `shared/`, a stdlib Python generator with `--check`, generated files committed, and a resolved fixture that both platforms' tests read.

### 1.5 Contrast today (measured on the candidates)

Every candidate passes its own pre-checks (on-accent on accent ≥ 4.5, accent on paper ≥ 4.18, ink on paper ≥ 15). Measured against the **shared** state colours:

- Light `warn` `#a86a12` is **3.86:1** on today's paper, and 3.85 to 3.99 on every candidate paper. It already fails AA today.
- Light `ok` `#2f7d4f` is 4.38 to 4.49 on 14 of the 20 candidate papers (just under 4.5).
- Everything else (danger, info, dark-mode states, `muted`, `accent-strong` on paper, surface and `accent-soft`, ink on `accent-soft`, on-accent on `accent-strong`) passes 4.5 on every candidate.
- Hue collisions (accent within 20° of a state colour): Signal, Crimson and Terracotta are near `danger`; Ochre, Signal and Desert are near `warn`; Pine is near `ok`. See OQ-7.
- Pre-existing and out of scope: `bg-danger text-white` in dark mode is about 2.6:1 (white on `#ff7b6e`). It's noted here, not fixed here.

---

## 2. Theme model **[tools]**

### 2.1 Source of truth: `shared/themes.json`

Hand-edited. The order of `themes` is the picker order. The values are the nine **authored roles** the candidates already use (copy a candidate from the design file as is, dropping its `checks`).

```json
{
  "version": 1,
  "default": "cobalt",
  "retired": {},
  "themes": [
    {
      "id": "cobalt",
      "name": "Cobalt",
      "blurb": "Confident blue on cool paper.",
      "light": {
        "paper": "#eef0f3",
        "surface": "#fcfcfd",
        "line": "#d0d4dd",
        "ink": "#17181c",
        "muted": "#5d626f",
        "accent": "#294ee0",
        "strong": "#1938b3",
        "on": "#ffffff",
        "soft": "#d6dcf5"
      },
      "dark": {
        "paper": "#0f1115",
        "surface": "#1a1d23",
        "line": "#32363e",
        "ink": "#ecedef",
        "muted": "#9fa3ac",
        "accent": "#8b9fee",
        "strong": "#c1cbf6",
        "on": "#080d21",
        "soft": "#1c254a"
      }
    }
  ]
}
```

Rules:

- `id` matches `^[a-z][a-z0-9-]{0,23}$`, is unique, and **never changes once shipped**: it's stored on devices. `name` is the display name (at most 16 characters); `blurb` is one short sentence (at most 60 characters), used as the accessibility hint.
- `default` MUST name a theme in `themes`.
- `retired` maps a removed theme's id to the id that replaces it (`{"lagoon": "teal"}`). A stored id that is retired resolves to its replacement; an unknown id resolves to `default`. Removing a shipped theme MUST add a `retired` entry.
- Each mode MAY carry an `overrides` object with literal values for the derived tokens (§2.2) when the formula gives a poor result. None are expected in v1.
- Validation (the generator refuses anything else): top-level keys exactly `version` (1), `default`, `retired`, `themes`; theme keys exactly `id`, `name`, `blurb`, `light`, `dark`; each mode has exactly the nine roles, plus optionally `overrides` whose keys are a subset of `sunken`, `ink-soft`, `line-strong`; every colour matches `^#[0-9a-f]{6}$` (lowercase); `themes` is not empty; a `retired` key is not a current id, and its target **is** a current id (one level only: no chains, no cycles; retiring a replacement means rewriting the entries that point at it).
- The candidate blurb "Default. Confident blue..." drops the "Default." prefix: the picker marks the default itself.

### 2.2 Theme tokens and derived values

The generator resolves each theme into the **12 theme tokens**, named as today's CSS tokens so no call site changes:

| Token           | From                                                               |
| --------------- | ------------------------------------------------------------------ |
| `paper`         | `paper`                                                            |
| `surface`       | `surface`                                                          |
| `sunken`        | light: `mix(paper, ink, 0.045)`; dark: `mix(paper, #000000, 0.30)` |
| `ink`           | `ink`                                                              |
| `ink-soft`      | `mix(ink, paper, 0.15)`                                            |
| `muted`         | `muted`                                                            |
| `line`          | `line`                                                             |
| `line-strong`   | `mix(line, ink, 0.14)`                                             |
| `accent`        | `accent`                                                           |
| `accent-strong` | `strong`                                                           |
| `accent-soft`   | `soft`                                                             |
| `on-accent`     | `on`                                                               |

`mix(a, b, t)` is a per-channel mix in gamma-encoded sRGB, rounded to the nearest integer: `a + (b − a) × t`. The ratios were fitted to today's palette (today's `sunken`, `ink-soft` and `line-strong` come out within 6/255 per channel of the hand-picked values; dark `sunken` is exact), so the derived tokens keep the same visual weight in every theme.

The **shared tokens** stay in `index.css` and `Colors.xcassets` and don't vary by theme: `ok`, `ok-soft`, `warn`, `warn-soft`, `danger`, `danger-soft`, `info`, `info-soft`, `series-1` to `series-6` (14 tokens).

- **State colours** don't follow the theme (appearance.md §4.3 already says a theme never re-colours semantic colours). They MUST pass the contrast rules in §2.4 against **every** theme's paper and surface. That needs light `ok` deepened to `#2e794d` and light `warn` to `#965e10` (OQ-6). The topic palette's green and amber don't change (appearance-vectors pins them), so appearance.md §3.1's note that green reuses `ok` becomes historical.
- **Chart series** stay fixed: they're a validated categorical set (index.css comment at `:37-39`) and a theme accent would collide with one of them.
- **Topic colours** don't change. A topic **without** a colour resolves to the **current theme's** `accent`, `accent-soft` and `on-accent` (and `accent-strong` for pressed and on-soft text), so it follows the theme as untinted chrome does.

### 2.3 Generator: `scripts/gen-themes.py`

A new top-level `scripts/` directory (stdlib-only Python 3, like `ios/scripts/gen-api-level.py`). `make themes` runs it; `--check` writes nothing and exits 1, naming the stale file, when any output differs. It validates the source (§2.1 rules, §2.4 contrast) before it writes anything, and refuses with a message that names the theme, mode, pair and ratio.

Outputs (all committed, all starting with a "Generated by scripts/gen-themes.py from shared/themes.json. Do not edit." header where the format allows one):

| Output                                                               | Content                                                                                                                                                                                                                                                                                                                                                                                  |
| -------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `shared/fixtures/theme-vectors.json`                                 | The resolved table: `{ "meta": {"generator": "scripts/gen-themes.py", "version": 1, "default", "retired", "tokens": [12 names]}, "themes": [ {"id", "name", "blurb", "light": {12 tokens}, "dark": {12 tokens}} ] }`. A README row is added in `shared/fixtures/README.md`.                                                                                                              |
| `frontend/src/themes.css`                                            | One `@theme { ... }` block with the **default** theme's light values (so Tailwind keeps generating `bg-paper` and the others), then one `:root[data-app-theme="<id>"] { ... }` block per non-default theme (light), then **one** `@media (prefers-color-scheme: dark)` block holding `:root { default dark }` followed by `:root[data-app-theme="<id>"] { dark }` per non-default theme. |
| `frontend/src/lib/themes.gen.ts`                                     | `export const THEMES = [...] as const` (id, name, blurb, light and dark token maps), `export type ThemeId`, `export const DEFAULT_THEME`, `export const RETIRED_THEMES`.                                                                                                                                                                                                                 |
| `ios/QuickrKit/Sources/QuickrUI/Resources/ThemeColors.xcassets/`     | One folder per theme with `"provides-namespace": true`, each holding 12 colour sets (any + dark, the same `Contents.json` shape as `Colors.xcassets`). Names resolve as `Color("cobalt/accent", bundle: .module)`.                                                                                                                                                                       |
| `ios/QuickrKit/Sources/QuickrUI/Tokens/ThemeCatalog.generated.swift` | `public enum ThemeCatalog { static let all: [ThemeInfo]; static let defaultID: String; static let retired: [String: String]; static let tokenNames: [String] }` with `ThemeInfo { id, name, blurb }`.                                                                                                                                                                                    |

Why this CSS shape works (the theme WP MUST keep these properties): `@theme` variables land in Tailwind's `theme` layer, and the generated blocks are unlayered, so they win. A bare `:root` inside the dark media query covers the default theme **and** any unknown id, so a stale or bogus `data-app-theme` still renders a complete theme. The dark block comes after every light block, so a non-default theme's dark values beat its light values at the same specificity. Two rules keep this sound, and the generator MUST follow them: it never emits a `[data-app-theme="<default>"]` selector (the default is only `@theme` plus the bare dark `:root`, so nothing more specific can shadow its dark values), and every non-default theme has a matching selector in **both** modes. TW proves it with computed styles (§7.3).

`index.css` loses the 12 theme tokens from both its `@theme` block and its dark block, and imports `./themes.css` next to `./topicColors.css`. `Colors.xcassets` loses the same 12 colour sets (14 remain).

### 2.4 Contrast rules (validated in the generator and in a test)

WCAG 2.x contrast ratios, checked for every theme in both modes, on the **resolved** tokens:

| Pair (foreground on background)                                          | Minimum |
| ------------------------------------------------------------------------ | ------- |
| `ink` on `paper`, `surface`, `sunken`                                    | 7.0     |
| `ink-soft` on `paper`, `surface`                                         | 7.0     |
| `muted` on `paper`, `surface`                                            | 4.5     |
| `accent-strong` on `paper`, `surface`, `accent-soft` (text)              | 4.5     |
| `on-accent` on `accent` and on `accent-strong`                           | 4.5     |
| `ink` on `accent-soft`                                                   | 4.5     |
| `accent` on `paper` and `surface` (UI component, WCAG 1.4.11)            | 3.0     |
| `line-strong` on `paper` (UI component boundary)                         | 1.5     |
| Shared `ok`, `warn`, `danger`, `info` on each theme's `paper`, `surface` | 4.5     |
| `ink` on shared `ok-soft`, `warn-soft`, `danger-soft`, `info-soft`       | 4.5     |

The **test** is `frontend/src/lib/themes.test.ts` (vitest, runs in `make check` and CI's `frontend` job). It reads `shared/fixtures/theme-vectors.json` and the shared tokens from `index.css` and asserts every row above, and that `THEMES` equals the fixture and contains `DEFAULT_THEME`. The `line-strong` floor is deliberately low: it's a hairline, and today's light value is about 1.7:1.

### 2.5 Freshness in CI

- `ci.yml`, `frontend` job: a step running `python3 scripts/gen-themes.py --check` and the generator's own tests (`python3 -m unittest discover -s scripts -p 'test_*.py'`) before `pnpm format:check`. `make check-themes` runs the same two commands, and `make check-frontend` runs it. `--check` exits 1 for stale outputs and 2 for an invalid source, so the two failures read differently.
- The generated TS and CSS are in `frontend/.prettierignore` (kept byte for byte, like `src/client`), and the generated Swift starts with `// swift-format-ignore-file`, so neither formatter fights the generator.
- `ios.yml:58`: the path regex's `shared/fixtures/` widens to `shared/` and gains `scripts/`, so a theme or icon edit runs the iOS gate.
- iOS: `ThemeCatalogTests` (host, `QuickrDesignTests`) checks `ThemeColors.xcassets` against `theme-vectors.json` (every theme, token and mode, and no extra folders or sets), reusing `TokenDriftTests.colorSet(_:in:)`. `TokenDriftTests` changes **in T0** to compare only the 14 shared tokens (a fixed list in the test): for each of them the catalogue matches `index.css`, light and dark, and the test ignores theme tokens in either file. So it passes before TI and TW, after either, and after both. TI then tightens it: `Colors.xcassets` holds exactly the 14.

---

## 3. iOS runtime theming **[ios]**

### 3.1 Decision: keep the `Color` API; make the token name theme-aware; let Observation repaint

`Color.qr.<token>` keeps its type and its 543 call sites. What changes is the **name** a theme token resolves to: `token("accent")` becomes `Color("<current theme id>/accent", bundle: .module)` from `ThemeColors.xcassets`, and the current theme id is read from an `Observable` runtime object. SwiftUI tracks every `Observable` property read during `body`, however the object was reached, so every view that reads a theme token re-renders when the theme changes, with no `.id` reset and no lost state.

Why this over the alternatives:

| Option                                                                                 | Cost                                                                                                                                                                                                                                                          | Widgets / Live Activity                                                                       | Verdict                                                                                      |
| -------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------- |
| **A. Theme-aware catalogue names + Observable runtime (chosen)**                       | ~12 files: `Palette.swift`, `TopicTheme.swift`, `TopicChrome.swift`, a new `ThemeRuntime.swift`, the catalogues, `QuickRApp.swift`, `WidgetBootstrap.swift`, 2 timeline providers, `RunActivityWidget.swift`, `StatsCharts.swift` (`Canvas`), the drift tests | Catalogue colours are archived by name; the system resolves light and dark itself             | **Chosen**                                                                                   |
| B. A custom `ShapeStyle` resolved from an environment value                            | Changes `.qr.x` from `Color` to a `ShapeStyle`: the 164 `Color.qr.` sites and every API that needs a `Color` (`.shadow(color:)`, `Gradient`, `.tint(Color)`, `TopicTheme`'s stored colours)                                                                   | Unverified that custom styles survive the widget archive                                      | Rejected: large diff, real risk                                                              |
| C. `UIColor(dynamicProvider:)` reading a custom `UITraitDefinition` bridged to SwiftUI | Small diff                                                                                                                                                                                                                                                    | A provider closure can't be archived; widgets and the Live Activity would fall back or freeze | Rejected for widgets; not worth two mechanisms                                               |
| D. A global theme plus `.id(theme)` on the root view                                   | Smallest diff                                                                                                                                                                                                                                                 | Same as A                                                                                     | Rejected: resets navigation and every `@State` on change (the picker itself would be popped) |

### 3.2 API (`ios/QuickrKit/Sources/QuickrUI/Tokens/ThemeRuntime.swift`)

Not iOS-only, like `TopicTheme`, so the host tests can run it. (`QuickrPalette` stays `#if os(iOS)`, so tests that go through `Color.qr` run in the iOS Unit plan, not on the host.)

```swift
/// The app theme this process renders with (themes.md §3). Thread-safe; reads are tracked by
/// Observation, so a SwiftUI body that reads a theme token re-renders when it changes.
public final class ThemeRuntime: Observable, Sendable {
    public static let shared = ThemeRuntime()
    /// The App Group defaults key (the app writes it; the extensions read it).
    public static let defaultsKey = "appTheme"

    /// The current theme (`registrar.access`).
    public var current: ThemeInfo { get }
    /// Resolves `retired`, falls back to `ThemeCatalog.defaultID` for unknown ids, and
    /// notifies observers only when the resolved id changes (`registrar.withMutation`).
    public func set(_ id: String)
    /// `set(defaults.string(forKey: defaultsKey) ?? default)`.
    public func load(from defaults: UserDefaults)
}

/// The colour for a theme or shared token: `"<theme>/<token>"` in ThemeColors.xcassets for the
/// 12 theme tokens, else the name in Colors.xcassets.
public enum ThemeTokens {
    public static func color(_ token: String, theme: ThemeInfo = ThemeRuntime.shared.current) -> Color
}
```

Storage: a `Mutex<ThemeInfo>` (Synchronization) plus an `ObservationRegistrar`. No `@MainActor`: widget timelines and the Live Activity render off the main actor.

Changes that follow:

- `QuickrPalette.token(_:)` (`Palette.swift:45`) calls `ThemeTokens.color(name, theme: theme ?? ThemeRuntime.shared.current)`. `QuickrPalette` gains `public init(theme: ThemeInfo? = nil)`; `.qr` stays `QuickrPalette()` (follows the runtime). The theme picker's previews use `QuickrPalette(theme: info)` to draw a theme that isn't current.
- `TopicTheme.init` and `TopicChrome.token` use `ThemeTokens.color` for the accent fallback; the topic-colour names still come from `TopicColors.xcassets`.
- `TopicTheme.default` (`TopicTheme.swift:43`) changes from `static let` to `static var`: a `let` would freeze the first theme it saw. Check the `@Entry var topicTheme` default the same way.
- **Audit:** any colour captured outside `body` freezes. The WP greps for `@State .*\.qr\.`, `static let .*\.qr\.`, stored `Color` properties built at init, and `Canvas {` closures that read tokens. `StatsCharts.swift:566` MUST read its colours in `body` and capture them in the closure (`let accent = Color.qr.accent`).
- `DesignCatalogView` lists the 12 theme tokens from `ThemeCatalog.tokenNames` and the 14 shared ones.

### 3.3 Persistence and launch

- **Per device**, in the App Group defaults under `appTheme` (OQ-4). The extensions read the same key. No server sync.
- `QuickRApp.init` calls `ThemeRuntime.shared.load(from: AppGroup.defaults)` before the first scene renders.
- DEBUG and UI tests: the launch argument `-QuickrTheme <id>` sets the runtime **without** persisting (so tests and `make ios-shots` can render any theme). It sits with the other `-Quickr*` arguments.
- Changing the theme (§6.1) writes the key, calls `ThemeRuntime.shared.set`, and then refreshes the out-of-process surfaces (§3.4).

### 3.4 Widgets, controls and the Live Activity

The extension reads the theme **at render time** from the App Group defaults. No theme goes into a timeline entry, the Live Activity attributes or the content state: the content state is also sent by the server's pushes (`live_activity.py`, `live-activity-vectors.json`), which don't know the device's theme, and the wire stays unchanged.

- `WidgetBootstrap.register` (`Widgets/WidgetBootstrap.swift:20`) calls `ThemeRuntime.shared.load(from:)` with the App Group suite.
- `TopicProvider`, `DueListProvider` (each timeline and snapshot method), the `ActivityConfiguration` Lock Screen closure (`RunActivityWidget.swift:14`) **and** its `dynamicIsland` closure call `load(from:)` again first, so a long-lived extension process picks up a change. `UserDefaults` reads are cheap and cross-process fresh.
- Why a process value and not a theme id in each `TimelineEntry`: there is one theme per device, so every entry wants the same value, and the newest one is the right one (an entry built before a change and rendered after it should show the new theme). Overlapping timeline requests read the same key. The entries and their vectors stay unchanged.
- After a change the app calls `WidgetCenter.shared.reloadAllTimelines()` and `ControlCenter.shared.reloadAllControls()`.
- **Live Activity:** the app SHOULD re-post each running activity's current content locally (`SystemRunActivityCenter.update(id:_:staleDate:)` with the unchanged state), which is expected to make the Lock Screen repaint. That's an assumption until TU's evidence shows it (§7.3); either way the next update (a tap or a server push) repaints it. A local update doesn't touch the push budget.
- **Assumptions to verify, not established facts:** that named catalogue colours from a namespaced folder in the SwiftPM resource bundle resolve in the widget extension and the Live Activity, light and dark; and the repaint above. TI's spike (§7.3) checks the first; TU checks the second.
- **Controls** stay system-tinted (OQ-10). **Siri / App Intents snippets** keep the system tint. **The launch screen** stays the system background. **The NSE** has no UI. None of these change.

---

## 4. iOS alternate app icons **[ios]** **[tools]**

### 4.1 Platform facts (Apple docs, read via DocC JSON)

- `UIApplication.setAlternateIconName(_:completionHandler:)` (and its `async` form) changes the icon; `nil` restores the primary. It works only when `supportsAlternateIcons` is true; `alternateIconName` returns the current alternate's name, or `nil` for the primary. Only the app can call it (not the extensions), and only in the foreground.
- **The system always shows an alert** ("You have changed the icon for 'trackR'.") after a successful change. There is no public way to suppress it, and the spec doesn't try.
- Build settings: `ASSETCATALOG_COMPILER_APPICON_NAME` names the primary set; `ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES` lists alternates by name; `ASSETCATALOG_COMPILER_INCLUDE_ALL_APPICON_ASSETS = YES` includes every app icon set in the target's catalogues. Xcode generates `CFBundleIcons` (`CFBundlePrimaryIcon`, `CFBundleAlternateIcons`) from them.
- iOS 18+ app icons support **Light, Dark and Tinted** variants in the asset catalogue (`luminosity` appearances, as `AppIcon.appiconset` already does). The icon WP MUST prove that an alternate set's dark variant shows on the simulator (home screen in dark mode); tinted is checked on the user's device (§7, IU).

### 4.2 Source of truth: `shared/icons.json` and `shared/icons/<id>.svg`

```json
{
  "version": 1,
  "default": "tally",
  "icons": [
    {
      "id": "tally",
      "name": "Tally",
      "blurb": "Four strokes and a slash.",
      "light": { "bg": "#294ee0", "fg": "#ffffff" },
      "dark": { "bg": "#0f1115", "fg": "#8b9fee" }
    }
  ]
}
```

- `id` follows the theme id rule and never changes once shipped (the system stores the alternate name `AppIcon-<id>`). Order = picker order.
- Default colours follow today's convention: light is the default theme's accent with a white glyph; dark is the default theme's dark paper with its dark accent glyph; tinted is a white glyph on transparent. Each icon has its **own** colours (OQ-3), so "Tally in Pine" is just another entry.
- `shared/icons/<id>.svg`: a 512-unit SVG made from the candidate generator (`icons.js`). The first element is `<rect id="bg" width="512" height="512" rx="116" fill="{{bg}}"/>`; the glyph follows and uses `{{fg}}`. Rules for the files: glyphs stay in the maskable safe zone (radius ≈ 205 around the centre); **no `<text>`** (the `tR` monogram MUST be outlined to paths, so rendering doesn't depend on installed fonts); **no holes punched with `{{bg}}`** (the running-track candidate's inner dot): use a `<mask>`, so the tinted variant, which has no background, stays correct.

### 4.3 Generator and assets

`scripts/gen-icons.py` (stdlib) validates `shared/icons.json` (keys as in §2.1's rules: exactly `version`, `default`, `icons`; icon keys exactly `id`, `name`, `blurb`, `light`, `dark`; each mode exactly `bg` and `fg`, lowercase `#rrggbb`; unique ids; `default` present) and the SVGs (each id has exactly one file and no file lacks an id; `{{bg}}`, `{{fg}}` and `id="bg"` present; no `<text>`; any `<mask>` is referenced). Its command contract:

- `gen-icons.py --svg <dir>` writes, for each id, `<id>-light.svg` (rect without `rx`), `<id>-dark.svg` (same, dark colours), `<id>-tinted.svg` (rect removed, `fg` white) and `icons.txt` (the ids in order, the default marked `primary`), into `<dir>` (which `icons.sh` makes with `mktemp -d`). The picker previews are rendered from the light and dark SVGs.
- `gen-icons.py` (no flag) writes the **text** outputs in place: `frontend/public/favicon.svg`, `frontend/src/lib/appMark.gen.ts` (the default glyph in `currentColor`, for the PWA header's `AppMark`) and `ios/App/Settings/App/AppIcons.generated.swift`. `--check` compares those three and exits 1 when stale; CI runs it in the `frontend` job next to the themes check, so stale metadata or a stale favicon fails CI even though PNGs aren't compared.

`ios/scripts/icons.sh` (rewritten; needs `python3`, `rsvg-convert` and `magick`, as today: `brew install librsvg imagemagick`; run from any directory, it resolves paths from `common.sh`'s `ROOT_DIR`) first **deletes** every `AppIcon*.appiconset` and every `icon-preview-*.imageset`, so a removed icon leaves nothing behind, then rasterises:

- The **default** icon → `ios/Resources/Assets.xcassets/AppIcon.appiconset` (unchanged name, so the primary icon setting doesn't move).
- Every other icon → `AppIcon-<id>.appiconset` beside it, the same three PNGs and `Contents.json` shape.
- Previews for the picker → `ios/Resources/IconPreviews.xcassets/icon-preview-<id>.imageset` (one 216 px PNG per appearance, light and dark: 72 pt at 3x, the picker's size in §6.1; corners left square, the view masks them). The alternate sets aren't loadable as `UIImage`, so the picker needs its own copies.
- `ios/App/Settings/App/AppIcons.generated.swift`: `enum AppIcons { static let all: [AppIconInfo] }` with `id`, `name`, `blurb` and `alternateName` (`nil` for the default, else `"AppIcon-<id>"`).
- `frontend/public/favicon.svg` ← the default icon (§5.3).

`project.yml`, target `QuickR`, base settings, adds `ASSETCATALOG_COMPILER_INCLUDE_ALL_APPICON_ASSETS: YES` (data-driven: no `project.yml` edit when the icon list changes) and keeps `ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon`.

`make icons` runs `python3 scripts/gen-icons.py`, `ios/scripts/icons.sh`, then `pnpm gen:icons` in `frontend/`. Outputs are committed, as today. Pixel output isn't checked in CI (it depends on local rasteriser versions); the **structure** is: `AppIconCatalogTests` (host, `AppTests` or `QuickrDesignTests` reading `ios/Resources`) asserts that each `icons.json` id has exactly one icon set (`AppIcon` for the default) with three 1024×1024 PNGs (read from the PNG header), light and dark without alpha, a preview image set, an `AppIcons.generated.swift` entry, and that no stray `AppIcon-*` set exists.

**Budget:** 1024 px flat-colour PNGs are about 10 to 40 KB each, so the 8 icons add well under 1 MB (measured: the icon sets and previews are 780 KB on disk). The WP reports the `.app` size before and after.

### 4.4 Behaviour

- Selecting an icon calls `setAlternateIconName(info.alternateName)` on the main actor. While it's in flight the grid is disabled. On success the selection follows `UIApplication.shared.alternateIconName`, read again after the call (the app stores nothing itself: the system remembers the icon, and a reinstall resets it to the default). On failure, a toast: "Couldn't change the icon" with the error's description, and the selection doesn't move.
- Call it only from a user action. Called while the launch is still settling, iOS cancels the change (`NSCocoaErrorDomain` 3072, seen in IA), so the DEBUG `-QuickrAppIcon` argument waits for the app to be active.
- `supportsAlternateIcons == false` → the App icon row is hidden.
- An `alternateIconName` that isn't in `AppIcons.all` (an icon removed in a later build) shows no selection, and the default row offers "Restore". Removed icons SHOULD be avoided: once shipped, an icon id should stay.

---

## 5. PWA **[pwa]**

### 5.1 Theme switching

`src/lib/theme.ts`:

```ts
export const THEME_KEY = `${STORAGE_PREFIX}theme`; // 'quickr.theme'
/** The stored theme, with RETIRED_THEMES applied; DEFAULT_THEME when unset or unknown. */
export function storedTheme(): ThemeId;
/** Sets <html data-app-theme> and both theme-color metas (light and dark values of `paper`). */
export function applyTheme(id: ThemeId, doc?: Document): void;
/** Persists (safe storage), applies, and notifies subscribers. */
export function setTheme(id: ThemeId): void;
/** useSyncExternalStore over the stored theme; also follows the `storage` event, so other tabs update. */
export function useTheme(): [ThemeId, (id: ThemeId) => void];
/** Back to DEFAULT_THEME in memory and on the page (for "Clear local data"). */
export function resetTheme(): void;
```

- The store keeps an **in-memory snapshot**: `setTheme` updates it and notifies subscribers even when the storage write fails (private mode, disabled storage), so the choice holds for the session instead of snapping back. `storedTheme()` seeds it at start.
- "Clear local data" (`src/lib/localData.ts` `clearLocalData`, which calls `clearStored()`) calls `resetTheme()` after it removes the keys, because a same-document removal fires no `storage` event. Another tab sees the key removed (`storage` event with `key === THEME_KEY` and `newValue === null`, or `key === null` for `clear()`) and resets too.

- **No flash:** `index.html` gets a tiny inline script in `<head>`, before the stylesheet, that copies `localStorage['quickr.theme']` into `document.documentElement.dataset.appTheme` when it matches `^[a-z][a-z0-9-]{0,23}$`, inside `try`/`catch`. It has no theme list: an unknown or retired id matches no generated selector, so the default theme renders (§2.3) until `main.tsx` calls `applyTheme(storedTheme())`, which maps retired ids and fixes the attribute and metas.
- **theme-color:** `applyTheme` sets the `content` of both existing metas (`media="(prefers-color-scheme: light)"` and `dark`) to that theme's light and dark `paper`, so no listener on the colour scheme is needed.
- **Manifest:** `background_color` and `theme_color` stay static (the install-time splash and title bar). They become the default theme's light paper (`#eef0f3` for Cobalt), read from `THEMES` in `vite.config.ts` rather than hard-coded.
- "Clear local data" removes `quickr.theme` with the other keys, which resets the theme to the default. That's acceptable and the dialog copy needn't change.

### 5.2 What's not possible on the web (said plainly)

- **The installed PWA icon can't change at runtime.** The manifest icons are read at install. On iOS the home-screen icon is the `apple-touch-icon` captured when the user added the page; it changes only if they remove the app and add it again. Android/Chrome may refresh the manifest icon on its own schedule, but a page can't choose a per-user icon.
- **The favicon can change** (swap the `<link rel="icon">` `href`), but only a browser tab shows it; an installed standalone PWA has no tab.
- **The manifest `theme_color` and splash can't follow the user's theme.** The `theme-color` meta can, and does (§5.1).
- So **the PWA has no icon picker** (OQ-5). Its static icons become the default icon, Tally in Cobalt (§5.3).

### 5.3 Static icons

The icon WP (§7, IA) regenerates `public/favicon.svg` from the default icon, then runs `pnpm gen:icons`. `pwa-assets.config.ts` replaces `ORANGE = '#e8590c'` with the default icon's light `bg` read from `shared/icons.json`. `scripts/gen-badge.js` reads the default glyph from `shared/icons/<default>.svg` (background removed, glyph white) instead of its inline copy. The comment in `favicon.svg` and the "signal-orange" comment at the top of `index.css` are updated.

---

## 6. Settings UI

Both pickers are **chunky** (#294): large tap targets (at least 56 pt / 56 px rows or cards), the selection obvious without colour alone (a check mark and a border), and a change applies immediately, with no Save button.

### 6.1 iOS

- **Placement:** a new **Appearance** section in `SettingsView`, between the access section and the Notifications section, from `App/Settings/App/AppAppearanceSection.swift`:
  - **Theme** row: `NavigationLink` (as `AppAboutSection`'s Licences) to `ThemePickerView`. Trailing content: a 20 pt swatch (accent dot on the paper) and the theme's name.
  - **App icon** row (only when `supportsAlternateIcons`): `NavigationLink` to `AppIconPickerView`. Trailing content: the current icon's 28 pt preview and its name.
  - Footer: "The theme applies to this iPhone, its widgets and Live Activities." (it sits under both rows, and the app icon is per device anyway).
- **`ThemePickerView`** (`App/Settings/App/ThemePickerView.swift`): a `ScrollView` with a `LazyVGrid` of theme cards: two adaptive columns, one column at accessibility text sizes. Each card draws a small mock in that theme via `QuickrPalette(theme:)`: the paper background, a surface tile with an ink title and a muted line, and an accent "Start" pill with on-accent text, for the **current** colour scheme, plus the name below. The selected card has a 2 pt `accent-strong` border and a check mark. Tapping applies the theme at once; the screen stays open (that proves §3.1: no rebuild).
- **`AppIconPickerView`** (`App/Settings/App/AppIconPickerView.swift`): a grid of icon previews (three columns, two at accessibility sizes), 72 pt with the continuous-corner app icon mask, the name beneath, the default labelled "Default". It's disabled while a change is in flight; §4.4 covers the alert and errors.
- **Accessibility:** each card or icon is one `Button` with `.accessibilityLabel(name)` (plus its caption, "Default" or "Restore", as `"<name>, Default"`: the card ignores its children, so a caption outside the label is never heard), `.accessibilityHint(blurb)`, and, when selected, `.accessibilityAddTraits(.isSelected)`. **Decision (branch review, 2026-12-01):** the trait only, no `.accessibilityValue("Selected")`: VoiceOver already says "Selected" for the trait, so a value made it say it twice; UI tests read `XCUIElement.isSelected`. The mock inside is `.accessibilityHidden(true)`. Accessibility identifiers: `settings.theme`, `settings.appIcon`, `theme.<id>`, `appIcon.<id>`. Text wraps at accessibility sizes; no truncation at XXXL. No animation beyond the system's (Reduce Motion needs nothing extra).

### 6.2 PWA

- **Placement:** a new `AppearanceSection` in `src/pages/AppSettingsPage.tsx`, directly after `InstallSection` (the "App" section), from `src/components/settings/AppearanceSection.tsx`.
- A `<fieldset>` with a visually hidden `<legend>Theme</legend>` and one native `<input type="radio" name="app-theme">` per theme, each wrapped in a `<label>` card (so arrow keys, Space and screen readers work with no custom ARIA). The card is a mock like iOS's, drawn by setting the theme's `--color-*` values as **inline CSS variables** on the card, for the current scheme (`useMediaQuery('(prefers-color-scheme: dark)')` in `lib/hooks.ts`). The Tailwind utilities inside then read the card's variables. The blurb is the radio's `aria-describedby`. The checked card has a 2 px `accent-strong` outline and a check icon. A grid of two columns from 360 px, three from `sm`.
- No icon picker (§5.2, OQ-5).

---

## 7. Work packages

### 7.1 Ordering and collisions

The rename WPs (`trackr/ios`, `trackr/web`, `trackr/docs`) only change visible strings, but they touch files this work also touches: `project.yml` and the Info.plists, `SettingsView.swift` and `Settings/App/*`, `index.html`, `vite.config.ts` and `AppSettingsPage.tsx`. So **every WP except T0 branches from `origin/feat/trackr` after T0 and the three rename PRs have merged**, and later waves branch after their predecessors in the graph have merged (no stacked branches). T0 touches none of the rename WPs' files and can start at once.

Shared-file hand-offs (each file has one owner per wave; later owners rebase onto the merged earlier change):

| File                           | Wave 1                 | Wave 2                             | Wave 3                   | Wave 4                 |
| ------------------------------ | ---------------------- | ---------------------------------- | ------------------------ | ---------------------- |
| `frontend/src/index.css`       | T0 (`ok`, `warn`)      | TW (drop tokens, import)           | IA (header comment only) |                        |
| `Colors.xcassets`              | T0 (`ok`, `warn`)      | TI (drop 12 sets)                  |                          |                        |
| `TokenDriftTests.swift`        | T0 (shared-14 compare) | TI (exactly 14)                    |                          |                        |
| `Makefile`                     | T0 (`themes`)          |                                    | IA (`icons`)             |                        |
| `.github/workflows/ci.yml`     | T0 (themes `--check`)  |                                    | IA (icons `--check`)     |                        |
| `project.yml`                  |                        |                                    | IA (include-all)         |                        |
| `App/Debug/*` launch arguments |                        | TI (`-QuickrTheme`)                | IA (`-QuickrAppIcon`)    |                        |
| `AppAppearanceSection.swift`   |                        |                                    | TU (creates)             | IU (adds the icon row) |
| `docs/specs/appearance.md`     |                        | TW (the "superseded in part" note) |                          |                        |

At most two implementers build at once: an **iOS lane** and a **tools/web lane**. At most two simulator users at once (TU and IA in wave 3), each on its own clone.

```
             ┌──────────────── rename WPs merged ─────────────────┐
T0 themes-data ──┬──> TI themes-ios ───> TU themes-ios-ui ──┬──> IU icons-ios-ui
 (tools)         │      (iOS lane)          (iOS lane)      │       (iOS lane)
                 └──> TW themes-web ───> IA icons-assets ───┘
                        (web lane)         (tools lane)
user's theme list ──> T0 (or a follow-up json edit)
user's icon list  ──> IA
```

Arrows inside a lane are lane order: IA has no data dependency on TW, only on the user's icon list. Waves: **1:** T0. **2:** TI ∥ TW. **3:** TU ∥ IA. **4:** IU. Each WP is one PR into `feat/trackr`, ready for review, with a Codex review, `make check` green and the evidence below under `docs/trackr/evidence/<wp>/`.

### 7.2 File ownership

| WP                   | Owns (creates or edits)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                 | Must not touch                                                                                                                  |
| -------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------- |
| **T0** themes-data   | `shared/themes.json`, `scripts/gen-themes.py`, `shared/fixtures/theme-vectors.json`, `shared/fixtures/README.md` (one row), generated `frontend/src/themes.css`, `frontend/src/lib/themes.gen.ts`, `ios/.../Resources/ThemeColors.xcassets/**`, `ios/.../Tokens/ThemeCatalog.generated.swift`, `frontend/src/lib/themes.test.ts`, `ios/.../QuickrDesignTests/ThemeCatalogTests.swift`, `Makefile` (`themes` target; `check-frontend` line), `.github/workflows/ci.yml` (one step), `.github/workflows/ios.yml` (path regex), `QuickrDesignTests/TokenDriftTests.swift` (shared-14 compare); in `index.css` and `Colors.xcassets` **only** the light `ok` and `warn` values (OQ-6), both in one commit                   | App code that consumes the output (tests may read it: vitest reads `../shared/fixtures` as the existing `*.vectors.test.ts` do) |
| **TI** themes-ios    | `QuickrUI/Tokens/{ThemeRuntime,Palette,TopicTheme,TopicChrome}.swift`, `QuickrUI/Resources/Colors.xcassets` (drop the 12 theme sets), `QuickrUI/Catalog/DesignCatalogView.swift`, `QuickrDesignTests/{TokenDriftTests,TopicThemeTests,TopicChromeTests,ThemeRuntimeTests}.swift`, `AppTests/ThemeResolutionTests.swift` (iOS Unit plan), `App/QuickRApp.swift`, the `-QuickrTheme` launch argument, the spike's DEBUG screen and UI test, `App/Stats/StatsCharts.swift` (Canvas), `Widgets/{WidgetBootstrap,TopicWidget,DueListWidget,RunActivityWidget}.swift` (load calls only), plus any file the §3.2 audit finds                                                                                                   | Settings UI, `project.yml`, `frontend/**`                                                                                       |
| **TW** themes-web    | `frontend/src/index.css` (drop the 12 theme tokens, import `themes.css`, update the header comment), `frontend/src/lib/theme.ts` (+ test), `frontend/src/main.tsx` (one call), `frontend/index.html` (boot script), `frontend/vite.config.ts` (manifest colours from `THEMES`), `src/components/settings/AppearanceSection.tsx` (+ test), `src/pages/AppSettingsPage.tsx` (one line), `src/lib/localData.ts` (the `resetTheme()` call), `src/components/ui/Icon.tsx` (a `palette` icon), the headless Playwright script kept with its evidence (`docs/trackr/evidence/themes-web/theme-shots.mjs`: Playwright isn't a frontend dependency)                                                                              | `ios/**`, icons                                                                                                                 |
| **TU** themes-ios-ui | `App/Settings/App/{AppAppearanceSection,ThemePickerView}.swift`, `App/Settings/SettingsView.swift` (one line), the theme-change refresh (widgets, controls, Live Activity re-post) in `App/LiveActivity/*` and `App/AppEnvironment.swift` as needed, `UITests/AppearanceUITests.swift`                                                                                                                                                                                                                                                                                                                                                                                                                                  | `QuickrUI/Tokens/**` (TI's), icons                                                                                              |
| **IA** icons-assets  | `shared/icons.json`, `shared/icons/*.svg`, `scripts/gen-icons.py`, `ios/scripts/icons.sh`, `ios/Resources/Assets.xcassets/**`, `ios/Resources/IconPreviews.xcassets/**`, `ios/App/Settings/App/AppIcons.generated.swift`, `project.yml` (one setting), `Makefile` (`icons` target), `ci.yml` (icons `--check` step), the DEBUG `-QuickrAppIcon <id>` launch argument, `frontend/public/{favicon.svg,favicon.ico,*.png}`, `frontend/pwa-assets.config.ts`, `frontend/scripts/gen-badge.js`, `AppIconCatalogTests.swift`, `scripts/test_gen_icons.py`, the PWA header's `AppMark` (`frontend/src/components/AppShell.tsx`, from `appMark.gen.ts`) and iOS's `QuickrMark` (`QuickrUI/Icons/QIcon.swift`, redrawn as Tally) | Settings UI (IU's)                                                                                                              |
| **IU** icons-ios-ui  | `App/Settings/App/AppIconPickerView.swift`, `AppAppearanceSection.swift` (add the row), `UITests/AppIconUITests.swift`                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                  | assets (IA's)                                                                                                                   |

`docs/specs/appearance.md` cross-references (§2.2's note about green, the default theme's accent in §4.1 and §4.3) go in **TW**'s PR, after `trackr/docs` has merged, as a short "Superseded in part by themes.md" note. `docs/ios/STATUS.md` lines go to team-lead as text.

### 7.3 Per-WP acceptance, done and evidence

**T0 themes-data** (tools lane; no simulator)

- Accept: `shared/themes.json` holds the user's list (or all 20 candidates until the list arrives; then a follow-up edit). `make themes` writes every §2.3 output and **replaces** `ThemeColors.xcassets` wholesale (removing a theme removes its folder). `--check` passes on a clean tree; it fails naming the file after a hand edit to a **generated** file, and after a valid edit to `themes.json` that isn't regenerated (a changed hex); an **invalid** edit fails validation instead, with its own message. Each of the three cases is a test (`scripts/test_gen_themes.py`, stdlib `unittest`, run by `make check-frontend` and the CI step). The generator refuses a source that breaks a §2.1 rule or a §2.4 pair, naming theme, mode, pair and ratio. A self-check in the generator (run by `make themes` and `--check`) feeds it today's nine `index.css` values and asserts the derived `sunken`, `ink-soft` and `line-strong` land within 6/255 per channel of today's.
- Tests: `themes.test.ts` (fixture ↔ `THEMES`, every §2.4 pair, default present, ids valid); `ThemeCatalogTests` (catalogue ↔ fixture) via `swift test --filter ThemeCatalogTests`. T0 deepens `ok` and `warn` (OQ-6) in the same PR, so every §2.4 row, shared colours included, is real from the start.
- Done: generated files committed; nothing consumes them yet, so the apps look the same apart from the deepened `ok` and `warn`.
- Evidence: `make themes` and `--check` output; the test counts.

**TI themes-ios** (iOS lane)

- **Spike first (gate):** before the rest of TI, a DEBUG screen (`App/Debug/ThemeSpikeView.swift`, reached by `-QuickrThemeSpike`) holds `@State` (a counter) and a pushed navigation level, shows tiles in `.qr.paper`, `.qr.accent` and a `TopicTheme.default` button, and has a button that cycles the theme. `ThemeSpikeUITests` taps the counter, cycles the theme, and asserts (1) the counter and the pushed level survived, and (2) the colour sampled from `XCUIElement.screenshot()` of the accent tile changed to the new theme's accent (±3 per channel), in light and dark (`XCUIDevice.shared.appearance`). The widget gallery under `-QuickrTheme pine` gives the same sample for widget and Live Activity views. **If the repaint part fails,** TI falls back to §3.1 option D, with the navigation path kept in `AppEnvironment` above the `.id`, and says so in the PR; the rest of the spec is unchanged.
- Accept: `Colors.xcassets` has 14 sets; `TokenDriftTests` expects 14 and passes. `ThemeRuntimeTests`: `set` resolves retired and unknown ids; (host) `withObservationTracking { _ = ThemeRuntime.shared.current }` and `{ _ = ThemeTokens.color("accent") }` fire `onChange` when the theme changes and not when it's set to the same id; `ThemeResolutionTests` (iOS Unit plan, since asset catalogues are compiled only by Xcode) resolves `ThemeTokens.color("accent", theme: <each theme>)` with `Color.resolve(in:)` in a light and a dark `EnvironmentValues` and matches `theme-vectors.json`, which proves the namespaced names resolve from the compiled bundle; `ThemeTokens.color` gives `"<id>/<token>"` for the 12 and the plain name for the 14; `TopicTheme.default` and `TopicChrome` follow the runtime theme (the accent tokens of whichever theme is set). `-QuickrTheme pine` renders Pine. The §3.2 audit's list (with each fix) is in the PR.
- Tests: host `swift test --filter` for the four suites; the compile check (`build-for-testing`); on a clone, `ThemeResolutionTests` and `ThemeSpikeUITests`, then the Unit plan.
- Evidence: `make ios-shots`-style light and dark screenshots of the home screen and a run screen for **Cobalt (default) and two others**, and the widget gallery (`-QuickrWidgetGallery home` and `la`, light and dark) in one non-default theme.

**TW themes-web** (web lane)

- Accept: `index.css` has no theme tokens and imports `themes.css`; `TokenDriftTests` still passes (the iOS side reads the 14). The boot script sets the attribute before first paint (no flash in the screenshot sequence); `applyTheme` updates both metas; retired and unknown ids fall back; a second tab follows a change (the `storage` event); the radio group is keyboard-operable; the manifest colours come from `THEMES`. The Playwright script (built app, `vite preview` on localhost) **asserts** `getComputedStyle(document.documentElement)` `--color-paper` and a `bg-paper` element's background for: no attribute, the default id, a non-default id and an unknown id, each under `emulateMedia({ colorScheme: 'light' })` and `'dark'`, against `THEMES`.
- Tests: `theme.test.ts` (storage, retired and unknown, metas, `storage` event including `key === null`, a failing storage write keeping the in-memory choice, `resetTheme` after `clearLocalData`), `AppearanceSection.test.tsx` (roles, names, descriptions, checked state, arrow-key change), updated `AppSettingsPage` tests; `pnpm test`, `pnpm build`, `make check`.
- Evidence: headless Playwright (own script, `localhost` only) screenshots, light and dark, of Settings ▸ Appearance and the home page (due topics from `shared/fixtures/api/listTopics.json`) for Cobalt and two other themes; `theme-color` meta values printed.

**TU themes-ios-ui** (iOS lane, simulator)

- Accept: §6.1 for the Theme row and `ThemePickerView`. Selecting a theme repaints the picker, the Settings list and (after going back) the home screen without a relaunch; the picker stays on screen after the tap. The choice persists across a relaunch. Widgets and controls reload; a running Live Activity repaints (§3.4). Each card carries the `.isSelected` trait when selected (§6.1's decision: no "Selected" value), which UI tests read as `isSelected`.
- Tests: `AppearanceUITests` on a sim clone: open Settings ▸ Theme, tap `theme.pine`, assert it `isSelected` and that the picker is still displayed, go back, relaunch, assert `settings.theme` shows "Pine". Typed once, asserted once. VoiceOver labels checked with the accessibility audit (`performAccessibilityAudit`) on the picker.
- Evidence: picker screenshots light and dark, at default and XXXL text (and a UI-test assertion that every card's name label is not truncated at XXXL: `label` equals the full name and the frame fits the screen width). A **real** running Live Activity on the simulator's Lock Screen: a screenshot before the change, right after it (shows whether the local re-post repainted; if not, the PR says so and §3.4's fallback applies), and after the next update (Pause). Real home-screen widgets are checked on the user's device with the TestFlight build (release checklist), since placing widgets can't be scripted on the simulator.

**IA icons-assets** (tools lane, one short simulator run)

- Accept: the user's icon list (8, Tally default) in `shared/icons.json` and `shared/icons/`; `make icons` regenerates everything in §4.3; `AppIconCatalogTests` passes; the PWA static icons are Tally in Cobalt; `project.yml` has the include-all setting; `xcodebuild` puts every alternate in the built `Info.plist`'s `CFBundleAlternateIcons` (shown with `plutil -p`), and those names equal `AppIcons.all`'s `alternateName`s (a check in the PR, by script). The DEBUG launch argument `-QuickrAppIcon <id>` calls `setAlternateIconName` at launch; with it, IA proves on the simulator that **one alternate** shows on the home screen, before IU builds the UI. (Done: Lap ring. With the system in dark mode the iOS 26 simulator's home screen kept the light variants, since the icon style is the home screen's own setting; IA instead checked that the compiled `Assets.car` has dark and tintable renditions for every set, and dark and tinted on screen move to the device check.)
- Evidence: a contact sheet PNG of every icon (light, dark, tinted); the simulator home screen with the new primary icon and with one alternate, each in light and dark; the `.app` size before and after; `gen-icons.py --check` output.

**IU icons-ios-ui** (iOS lane, simulator)

- Accept: §4.4 and §6.1 for the App icon row and `AppIconPickerView`.
- Tests: `AppIconUITests` on a sim clone: tap `appIcon.ring`, accept the SpringBoard alert locale-independently (wait for `springboard.alerts.firstMatch`, then tap its only button, `buttons.firstMatch`), assert `appIcon.ring` `isSelected`; tap the default, accept, assert the default `isSelected`. The selection is driven by `alternateIconName` (§4.4), so these assertions observe it. No retries.
- Evidence: the picker light and dark; the simulator home screen with an alternate icon in light and dark mode. Tinted mode is checked on the user's device with the TestFlight build and noted in the release checklist (the simulator can't switch the home screen to tinted from the command line).

---

## 8. Decided (2026-11-30)

The user's decisions on the open questions of revision 2 (earlier sections cite them as OQ-1 to OQ-11). The recommendations stand as the defaults; the user may still override any of them.

1. **Themes:** 19 ship: every candidate except Ochre, in the candidates' order, Cobalt first and the default (`shared/themes.json`). Signal's blurb became "The original orange, deepened to pass AA." (the candidate's "Today's orange" would be wrong once Cobalt is the default).
2. **Icons:** 8 ship, the user's final list (2026-11-30), which lowers the minimum from 10: Tally (default), Lap ring, Tally slanted, t with speed lines, Habit grid, tR monogram (outlined to paths from Bricolage Grotesque Bold), Target and Progress rings, in that order (`shared/icons.json`). All 8 use the default theme's colours (decision 3).
3. **Icon colour doesn't follow the theme.** Each icon has fixed colours (Cobalt by default); colour variants, if wanted, are separate icons.
4. **The theme is per device.** No server sync.
5. **No icon picker on the PWA.** It ships Tally in Cobalt.
6. **Shared light `ok` and `warn` are deepened** to `#2e794d` and `#965e10` (from `#2f7d4f` and `#a86a12`), in T0, in `index.css` and `Colors.xcassets` together. Topic green and amber don't change.
7. **All 19 themes stay, including those near a state colour** (Signal, Crimson and Terracotta near `danger`; Signal and Desert near `warn`; Pine near `ok`). Semantic buttons keep their labels and icons.
8. **The Live Activity is re-posted locally on a theme change** (§3.4); otherwise it repaints at the next update.
9. **Existing users get Cobalt on update**, with no migration code.
10. **Controls and Siri snippets stay system-tinted** in this pass.
11. **App icons stay PNG app icon sets**, not Icon Composer `.icon` files.

## 9. Not in scope

The per-topic colours; a light/dark override in the app; the type scale, spacing and target sizes of the #294 design pass (beyond the pickers' own sizes); themed controls, Siri snippets and the launch screen; the server, API and MCP; the white-on-`danger` contrast in dark mode (§1.5).

## 10. Review log

### Round 1 (Codex, 2026-11-30)

| #   | Severity | Finding                                                                                                                      | Resolution                                                                                                                                                                                                         |
| --- | -------- | ---------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| 1   | High     | TW merged before TI would break `TokenDriftTests` (26 tokens expected)                                                       | The test changes in T0 to compare only the 14 shared tokens (§2.5); hand-off table in §7.1                                                                                                                         |
| 2   | High     | A process-wide theme in the widget extension isn't tied to the entry it renders; the Dynamic Island closure needs a load too | Load added to the `dynamicIsland` closure; why a process value is right for a device-wide setting is stated (§3.4); repaint relabelled as an assumption to verify                                                  |
| 3   | High     | No integration gate for the Observation repaint or for namespaced colours resolving from the compiled bundle                 | TI starts with a spike (state kept, pixel-sampled repaint, light and dark) and `ThemeResolutionTests` on the iOS Unit plan; fallback to option D named (§7.3)                                                      |
| 4   | Medium   | CSS specificity argument incomplete                                                                                          | Two generator rules (no default-id selector; both modes for every non-default theme) and a computed-style Playwright assertion over default, non-default, unknown and no attribute, light and dark (§2.3, §7.3 TW) |
| 5   | Medium   | A failed storage write or a same-tab clear leaves the PWA state wrong                                                        | In-memory snapshot, `resetTheme()` from `clearLocalData`, `storage` events with `key === null` (§5.1)                                                                                                              |
| 6   | Medium   | The alternate-icon proof came only at IU                                                                                     | IA adds `-QuickrAppIcon <id>` and proves one alternate in light and dark, plus plist names equal `alternateName`s (§7.3 IA)                                                                                        |
| 7   | Medium   | Validation and freshness ambiguous                                                                                           | Exact keys, hex format, `retired` rules (one level, no cycles); stale-output vs invalid-input vs unregenerated-edit tests; wholesale replacement of the catalogue (§2.1, §7.3 T0)                                  |
| 8   | Medium   | T0 ownership row malformed; tests reading generated output                                                                   | Row fixed; test-only consumers allowed (§7.2)                                                                                                                                                                      |
| 9   | Medium   | Icon generator contract and freshness undefined                                                                              | `--svg <dir>`, in-place text outputs with `--check` in CI, stale-set deletion, tool list (§4.3)                                                                                                                    |
| 10  | Medium   | Shared-file collisions between waves                                                                                         | Per-file, per-wave hand-off table; later waves branch after predecessors merge; `appearance.md` note moved to TW, after `trackr/docs` (§7.1, §7.2)                                                                 |
| 11  | Medium   | Host tests can't use `Color.qr` (`#if os(iOS)`)                                                                              | Host tests use `ThemeRuntime` and `ThemeTokens`; `Color` resolution runs in the iOS Unit plan (§3.2, §7.3 TI)                                                                                                      |
| 12  | Low      | Malformed grep command                                                                                                       | Fixed (§1.1)                                                                                                                                                                                                       |
| 13  | Low      | Real widget and Live Activity checks missing                                                                                 | Real Lock Screen Live Activity before, after and after the next update (TU); real widgets on device via the release checklist (§7.3 TU)                                                                            |
| 14  | Low      | Selected state and the icon alert not observable in a locale-independent way                                                 | The `.isSelected` trait, read as `isSelected` (first `.accessibilityValue("Selected")`; dropped in the branch review, §6.1); the alert's only button via `firstMatch`; XXXL truncation asserted (§6.1, §7.3)                                                                                                 |
