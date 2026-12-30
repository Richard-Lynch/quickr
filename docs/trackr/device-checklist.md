# trackR v0.4.5 device checklist (run on the TestFlight build)

Things the simulator can't prove for #339. Run them on the iPhone with the
v0.4.5 TestFlight build. Tick each box, or file an issue with what you saw.

No api_level change, so the deploy order doesn't matter: the server and the
app can update in either order.

## Before you start

- [ ] In App Store Connect ▸ App Information, change the app **Name** to
      trackR, so TestFlight shows the new name. The bundle id doesn't change.
- [ ] Install the v0.4.5 build over the current one. Your data, widgets,
      Shortcuts and server login carry over, because the bundle id and App Group
      are unchanged.

## Name

- [ ] The home-screen label, Settings ▸ Notifications and the widget gallery
      all say **trackR**.
- [ ] Siri: "Log *<topic>* in trackR" works. Then try the old name, "Log
      *<topic>* in quickR". The alias (`INAlternativeAppNames`) is documented
      only for SiriKit, so it may not work with App Shortcuts. Note which.

## Themes (Settings ▸ Appearance ▸ Theme)

- [ ] Pick a non-default theme (e.g. Pine). The app repaints at once, and the
      picker stays open.
- [ ] Home-screen widgets repaint in the new theme within a few seconds, in
      light and dark mode.
- [ ] With a run going, the Lock Screen Live Activity and the Dynamic Island
      repaint in the new theme. The primary button's label stays readable.
- [ ] Relaunch: the theme is kept.

## App icons (Settings ▸ Appearance ▸ App icon)

- [ ] Pick Lap ring and accept the system alert. The home-screen icon changes.
- [ ] Home Screen ▸ Edit ▸ Customize ▸ **Dark**: the icon shows its dark
      variant. (The simulator couldn't show this.)
- [ ] Customize ▸ **Tinted**: the icon shows a tinted glyph, not a white square.
- [ ] Back to Tally (the default): the alert appears and the icon restores.

## PWA

- [ ] The installed PWA's icon is still the old one until you remove it and add
      it again (expected). After re-adding, it's Tally in Cobalt and named
      trackR.
- [ ] Settings ▸ Appearance in the PWA switches theme, and the status bar colour
      follows.
