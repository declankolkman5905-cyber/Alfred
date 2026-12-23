# Alfred and Stardive: design comparison

Stardive: <https://github.com/DanielOu1208/stardive> (Daniel Ou, Apache License 2.0).
Source read on 2026-12-23 from its `main` branch.

## Side by side

| | Alfred (this repo) | Stardive |
|---|---|---|
| Phone and OS | iPhone only, iOS 17+ | iPhone, newer iOS |
| Voice | On-device speech and wake words ("Alfred"), many AI providers | Soniox speech, OpenRouter models |
| Screen | The owner shares the screen with ReplayKit. Pilot mode tells the owner the next step (`point`, `open_url`, `run_shortcut`, `say`, `wait`, `done`) | No screen share |
| Who acts | The owner. Alfred's hand shows where to tap; Face ID for risky steps | Stardive itself. It taps, types and swipes through a separate UI-test runner (vendored iCTRL) paired over USB with `iproxy` |
| Always-on window | Timer Live Activity on the Lock Screen and Dynamic Island (`TimerActivity.swift`, `TimerWidget.swift`) | One Live Activity for the session: phase icon, label, the latest "heard" line, a 3-second risk countdown, Stop and Cancel buttons (`IslandController.swift`, `StardiveLiveActivity.swift`) |
| Floating window over other apps | "Float over other apps" switch. The window is the Live Activity adapted from Stardive (below) | No window over other apps either; the Dynamic Island and Lock Screen are the always-visible part |

## What Alfred took from Stardive

- `App/FloatingButlerActivity.swift` (from `Shared/StardiveActivityAttributes.swift`
  and `Shared/StopSessionIntent.swift`): the attributes and phases for the Lock Screen and
  Dynamic Island, and a Stop button that posts a note inside the app without opening it.
- `Widgets/FloatingButlerLiveActivity.swift` (from `Widgets/StardiveLiveActivity.swift`):
  the expanded card, the Dynamic Island layout, the phase icon and the Stop button.
- `App/FloatingButler.swift` (from `App/IslandController.swift`): `start`, `update` and
  `stop` for the Live Activity. Alfred's version keeps no timer state: the pilot part calls
  these when it has something to show.

Changes made for Alfred: new names, a `guiding` phase and a `hint` line (where to tap) in
place of `heard`, no 3-second countdown or Cancel button (Face ID already covers risky steps),
and `#if !targetEnvironment(macCatalyst)` around the ActivityKit code, like `LiveTimer.swift`.

## What Alfred did not take

- The iCTRL runner, USB pairing and the RPC layer: Alfred does not control the phone.
  "You do the tapping."
- OpenRouter, Soniox and the agent loop: Alfred has its own model list and pilot mode.
- The "Automation Running" banner: not needed when Alfred does not drive the screen.

## Licence

Stardive is Apache License 2.0, Copyright 2026 Daniel Ou. The adapted files keep a header
that names Stardive and the original file. See `THIRD_PARTY_NOTICES.md`.
