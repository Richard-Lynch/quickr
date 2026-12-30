# TU themes-ios-ui: evidence

Simulator: a clone of `quickR iOS-26-0` (iPhone 17, iOS 26.0), Debug build of this branch. The theme is always set **through the picker** (Settings ▸ Appearance ▸ Theme), never by a launch argument. Shots come from a throwaway XCUITest (`ThemeEvidenceUITests`, **not committed**), downscaled to 50%.

## Picker and Settings

- `picker-{default,xxxl}-{light,dark}.png`: the picker right after tapping Pine, at the default text size and at AccessibilityXXXL (one column). Pine is selected (check and 2 pt border), and the picker has repainted in Pine around it without leaving the screen.
- `settings-{default,xxxl}-{light,dark}.png`: Settings with the Appearance section and its Theme row (swatch and name). These are taken before the pick, so they show the default theme.

## A real Live Activity (§3.4)

A real ActivityKit activity: the UI-test launch with DEBUG `-QuickrLiveActivities` and `-QuickrSharedTheme`, so the theme is stored in the App Group, where the extension reads it. The flow:

1. Start Morning's run, then pull down Notification Center, which shows the Lock Screen presentation (`la-<mode>-1-before`, Cobalt).
2. In the app: back to Home, then Settings ▸ Theme ▸ Pine. Then Notification Center again (`la-<mode>-2-after-change`): **the local re-post repainted it in Pine at once**, before any other update.
3. The activity's own Pause button, which is the next update (`la-<mode>-3-after-pause`): still Pine, now with Resume.

The primary button ("Next: Dress") draws its label in the fill's paired on-colour (`on-accent` on `accent`, or the topic's `on` on its tint). Before the review fix it used `.borderedProminent`, which always labels in white, and that was unreadable on a dark theme's light accent. `ThemeResolutionTests` checks the pair at AA in every theme, light and dark, plain and pressed.

The system draws the Lock Screen presentation with the **dark** values in both appearances here: Cobalt's dark accent `#8b9fee`, then Pine's dark accent. So the "light" set shows the same palette as the dark set, and that's the system's choice, not the app's.

## A real Home Screen widget

`widget-pine-{light,dark}.png`: the topic widget (Water, from the shared demo store), placed on the Home Screen and rendered by the widget extension, after Pine was picked in the app (the demo launch's theme lives in the App Group). Light and dark show Pine's light and dark tokens.
