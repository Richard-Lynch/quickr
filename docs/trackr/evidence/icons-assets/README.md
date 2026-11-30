# IA icons-assets evidence (2026-11-30)

- `contact-sheet.png`: the 8 icons from `make icons` in the order of `shared/icons.json` (tally,
  ring, tally-slant, t-speed, grid, tr, target, rings), each as light, dark and tinted (the tinted
  PNG is a white glyph on transparent, shown on grey).
- `pwa-icons.png`: the PWA's maskable 512, Apple touch 180, 192 and the notification badge (on dark
  grey), all Tally in Cobalt.
- `plist-check.txt`: the built QuickR.app's `CFBundleAlternateIcons` (from
  `ASSETCATALOG_COMPILER_INCLUDE_ALL_APPICON_ASSETS`) equal `AppIcons.generated.swift`'s
  `alternateName`s; the primary is `AppIcon`.
- Simulator (own clone of "quickR iOS-26-0", iOS 26), Debug build:
  - `sim-home-primary-light.png`: the new primary icon (Tally) on the home screen.
  - `sim-alert-ring.png`: `-QuickrAppIcon ring` at launch, the system's "You have changed the icon"
    alert with the Lap ring icon.
  - `sim-home-ring-light.png`, `sim-home-icons.png` (crops: primary light, primary with the system
    in dark, ring light, ring with the system in dark).
  - The first try failed with NSCocoaErrorDomain 3072 "The operation was cancelled": iOS cancels a
    change made while the launch is still settling. The launch argument now waits for the app to
    be active (and IU's picker only calls it on a tap).
- **Dark and tinted on screen are not proven on the simulator.** With the system in dark mode the
  iOS 26 home screen still drew the light variants (the icon style is the home screen's own
  Customize setting, which `simctl` can't change). What is proven: the compiled `Assets.car` has
  `(any)`, `UIAppearanceDark` and `ISAppearanceTintable` renditions for `AppIcon` and every
  `AppIcon-<id>` (`xcrun assetutil --info`). Check dark and tinted on the user's device with the
  TestFlight build (release checklist).
- Size: the icon PNGs in the repo went from 58 KB (one set) to 632 KB (8 sets and 8 previews); the
  built app's `Assets.car` is 500 KB.
