# IU icons-ios-ui: evidence

Simulator: a clone of `quickR iOS-26-0` (iPhone 17, iOS 26.0), Debug build of this branch. The shots are `AppIconUITests`' own attachments, downscaled to 50%. Each test starts on Tally, picks Lap ring through the picker (accepting iOS's alert), and goes back to Tally.

- `appicon-{light,dark}-1-picker-default.png`: the picker with Tally, the default, selected. The previews follow the colour scheme (each icon's light or dark preview).
- `appicon-{light,dark}-2-picker-ring.png`: right after picking Lap ring (check and border).
- `appicon-{light,dark}-3-home-ring.png`: the Home Screen with the alternate icon (Lap ring) under the app's name.

The simulator's Home Screen draws the light variant of the alternate icon even in dark mode. IA found the same: the dark and tinted variants go on the device checklist, checked with the TestFlight build.
