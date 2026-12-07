# AGENTS.md

Guidance for coding agents working on Pwr, a SwiftUI `MenuBarExtra` app that shows battery and charger stats on macOS 27+.

## Build and verify

- The Xcode project is generated. Edit `project.yml`, never `Pwr.xcodeproj`, which is git-ignored. Run `xcodegen generate` after adding or removing files.
- Build: `xcodebuild -project Pwr.xcodeproj -scheme Pwr -configuration Debug -derivedDataPath build build`
- The build must stay free of warnings under Swift 6 with `SWIFT_STRICT_CONCURRENCY: complete`.
- Check UI changes visually with `Pwr --snapshot <dir> [--demo-session]`, which writes `panel-light.png` and `panel-dark.png`. Scripted clicks on the menu bar item do **not** open the panel, so use this instead.
- `ImageRenderer` cannot draw AppKit-backed views. It draws a yellow "prohibited" placeholder instead. That's why `PopoverView(tracksWindow: false)` exists for snapshots.
- For logic in `ChargeSession.swift` (thinning, gaps, energy math, `ChartScale`), the file only depends on Foundation. Compile it together with a scratch `main.swift` using `swiftc` and assert on the output.

## Layout

| File | Role |
|---|---|
| `Pwr/PowerSnapshot.swift` | Reads `AppleSmartBattery` from the IORegistry into a typed, all-optional struct, and derives `ChargeState`. |
| `Pwr/PowerMonitor.swift` | `@MainActor @Observable`. Handles polling cadence, IOPS notifications, session recording/saving, and publishing. |
| `Pwr/ChargeSession.swift` | Session model (samples since plug or unplug), gap flags, thinning, `Summary` for the chart, `ChartScale` axis logic, and JSON persistence. |
| `Pwr/MenuBarLabel.swift` | `MenuBarContent`, the exact icon and text of the status item. It is also the menu bar's change key. |
| `Pwr/PopoverView.swift` | The panel UI. |
| `Pwr/Components/SessionChart.swift` | The "This Charge" Swift Charts graph. |
| `Pwr/Components/WindowVisibility.swift` | Detects the panel opening and closing from its `NSWindow`. |
| `Pwr/DebugSnapshot.swift` | DEBUG-only `--snapshot` / `--test-visibility` helpers. |

## Invariants: don't regress these

- **Units:** IORegistry reports millivolts, milliamps and milliwatts. `Amperage`/`InstantAmperage` are signed values that may arrive as unsigned bit patterns, so read them through `Int64(bitPattern:)`. `AvgTimeTo*` of 65535 means "calculating". Battery health is `NominalChargeCapacity / DesignCapacity`, which matches System Settings, not `AppleRawMaxCapacity`.
- **Energy use:** a closed panel must not be re-rendered on every poll.
  - `snapshot` is published while the panel is closed only when `MenuBarContent` changes.
  - The live `session` is `@ObservationIgnored`. `sessionSummary` is published only while the panel is open, when it opens, or at a session boundary.
- **Panel detection:** use `WindowVisibilityReader`, not `onAppear`/`onDisappear`, because MenuBarExtra keeps its content alive. KVO on `isVisible` is the primary signal. Occlusion notifications aren't delivered in every environment.
- **Sessions:**
  - Gaps are decided when a sample is appended (`gapBefore`), never re-derived from spacing.
  - Thinning re-bins by time and keeps each segment's first and last samples, so boundaries and energy totals don't drift.
  - Samples closer than `minSpacing` replace the previous one rather than being dropped.
  - A source flip that reverts within 60 s resumes the previous session.
- **Persistence:** save in the background every 10 min and at session boundaries, and synchronously on quit or sleep. Never save on every sample.
- **IOPS run loop source:** it uses an unretained context pointer, so `deinit` must remove and invalidate it. Add it in `.commonModes`.

## Style

- Minimal, native look: system fonts, `.monospacedDigit()` on every number, secondary and tertiary foreground styles, hairline dividers. One accent per meaning: green for charging, teal for battery flow, orange for warnings and battery usage.
- Hide rows that have no data rather than showing "—".
- Keep comments to the *why*.
