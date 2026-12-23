# Freebuff report: float over other apps

2026-12-23. Branch `freebuff-work` in `declankolkman5905-cyber/Jarvis`, based on `alfred-ultron`.

## What changed

- `App/Store.swift`: `Settings.floatButler` (Bool). Stored in `UserDefaults` under `floatButler`;
  a missing value loads as `false`.
- `App/Voice.swift`: in `VoiceSettingsSection`, right after "Always listen for wake words", the
  toggle "Float over other apps" with the footer text. It shows only when
  `FloatingButler.isSupported` is true. The switch is not connected to anything else.
- `App/FloatingButler.swift`: the small `FloatingButler` type. `isSupported` is true on iPhone
  (`UIDevice.current.userInterfaceIdiom == .phone`), so the branch compiles and the switch shows
  on iPhone. It also has `start`, `update` and `stop` for the Live Activity window.
- `Tests/FloatButlerSettingTests.swift`: new tests: the switch is off on a new install, its value
  is remembered, and `FloatingButler.isSupported` is true on iPhone.
- Floating butler Live Activity, adapted from Stardive by Daniel Ou (Apache 2.0):
  - `App/FloatingButlerActivity.swift`: `FloatingButlerActivityAttributes` and
    `StopFloatingButlerIntent`.
  - `Widgets/FloatingButlerLiveActivity.swift`: the Lock Screen card and Dynamic Island layout.
  - `Widgets/AlfredWidgetBundle.swift`: adds `FloatingButlerLiveActivity()`.
  - `project.yml`: the `AlfredWidgets` target also compiles `App/FloatingButlerActivity.swift`.
  - `docs/STARDIVE_COMPARISON.md`: design comparison of Alfred and Stardive.
  - `THIRD_PARTY_NOTICES.md`: Stardive attribution.

## What ran here

- `swiftc -parse` on the changed and new Swift files: no syntax errors.
- `typecheck-linux/` (Swift 6.1 for Linux, free): the real `App/Store.swift`,
  `App/FloatingButler.swift` (the real one, with iPhone `isSupported`), `App/FloatingButlerActivity.swift`
  and the new test file compile; `swift test` passes: 3 tests, 0 failures. The new `App/Voice.swift`
  block type-checks in a SwiftUI-like ViewBuilder against the real `Settings` and `FloatingButler`.
- Not run: a full iOS build (needs Xcode and the Apple frameworks) and the real
  `sh ../typecheck/quick.sh "$PWD" freebuff` (that script is not in this workspace). The Live
  Activity widget and intents got a syntax check here, not an Xcode build.

## What I am unsure about

- `secondAI` is not in `App/Store.swift` on `alfred-ultron`. I copied the save and load pattern
  of the other Bool switches (`showNoveltyVoices`).
- The switch is not connected to the window yet. `FloatingButler.start(_:)`, `.update(_:)` and
  `.stop()` are ready for the part that shows the window when you leave Alfred. The Stop button
  posts `.floatingButlerStopRequested`.
- The full Apache-2.0 license text is not copied into this repo yet; `THIRD_PARTY_NOTICES.md`
  says where it is.
- Base branch is `alfred-ultron`. If the folder you started is on another branch, cherry-pick
  or merge `freebuff-work`.
