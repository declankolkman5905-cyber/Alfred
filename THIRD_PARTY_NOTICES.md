# Third-party notices

## Stardive

The floating butler Live Activity is adapted from Stardive.

- Project: <https://github.com/DanielOu1208/stardive>
- Copyright 2026 Daniel Ou
- License: Apache License, Version 2.0 (<https://www.apache.org/licenses/LICENSE-2.0>).
  The full license text is the `LICENSE` file in the Stardive repository.

Files adapted for Alfred (each file header names the original and the changes):

| Alfred file | Stardive file |
|---|---|
| `App/FloatingButlerActivity.swift` | `Shared/StardiveActivityAttributes.swift`, `Shared/StopSessionIntent.swift` |
| `App/FloatingButler.swift` (start / update / stop) | `App/IslandController.swift` |
| `Widgets/FloatingButlerLiveActivity.swift` | `Widgets/StardiveLiveActivity.swift` |

See `docs/STARDIVE_COMPARISON.md` for the design comparison.
