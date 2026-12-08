# Pwr

A minimal macOS menu bar app for your MacBook's battery and charger: percentage, charging state, live wattage, and a graph of the current charge.

<p align="center">
  <img src="docs/panel-light.png" width="300" alt="Pwr panel, light mode">
  <img src="docs/panel-dark.png" width="300" alt="Pwr panel, dark mode">
</p>

## Features

- **Menu bar:** battery icon plus `94% +25W` while power comes in from the charger, or `94% −6W` while the battery drains. You can switch to percentage only, watts only, or icon only.
- **Status:** charging with time to full, fully charged, charging paused (charge limit or Optimized Charging), "charger can't keep up" when the battery drains while plugged in, and on battery with time left.
- **Power:** charger rating and negotiated voltage/current (e.g. 100 W at 20 V · 5 A), live watts from the wall, system load, and watts into or out of the battery.
- **Using Power:** where the watts are going right now.
  - A bar splits the Mac's total draw into Processor, Graphics, Neural Engine, Memory, and Display & other.
  - The top apps are ranked by processor watts, with helper processes grouped under their app.
  - Processor use by root-owned processes (WindowServer, kernel_task) is shown as one "System processes" line.
  - Measured only while the panel is open.
- **This Charge graph:** charger and battery wattage since you plugged in, so you can see the ramp-up, plateau and taper.
  - The axis bounds are chosen automatically, and the charger's limit is drawn when the graph gets close to it.
  - Hover to inspect any moment. Peak, average and energy delivered (Wh) are shown below.
  - Gaps from sleep are shown as gaps.
  - A brief cable bump doesn't reset the session, and the session survives relaunching the app.
  - On battery, the same graph shows what the Mac is using.
- **Battery:** health (relative to design capacity, matching System Settings), cycle count, capacity in mAh, and temperature where available.
- **Light on resources:** while the panel is closed, Pwr polls every 15 s, or every 5 s if the menu bar shows watts. Plug and unplug events arrive instantly from the system, and the menu bar only redraws when its text changes.

Battery and charger data comes from the public `AppleSmartBattery` IORegistry entry and IOKit power-source notifications. The per-component breakdown uses the private IOReport library (its "Energy Model" group, loaded with `dlopen`), so it may break in a future macOS. Per-app figures come from each process's energy counter (`proc_pid_rusage`). Pwr needs no root access and no network.

## Requirements

- macOS 27 or later
- Xcode 27+
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

## Build and run

```bash
xcodegen generate
xcodebuild -project Pwr.xcodeproj -scheme Pwr -configuration Release -derivedDataPath build build
open build/Build/Products/Release/Pwr.app
```

To install it, copy `Pwr.app` to `/Applications`, then turn on **Launch at Login** from the gear menu in the panel.

To hide the system's own battery icon, ⌘-drag it out of the menu bar, or turn it off under System Settings → Menu Bar → Battery.

## Debug helpers

Debug builds accept these flags:

```bash
# Render the panel (light and dark) to PNGs; add --demo-session for a sample 80-minute charge
build/Build/Products/Debug/Pwr.app/Contents/MacOS/Pwr --snapshot <dir> [--demo-session]

# Print one real energy reading (components and top apps)
build/Build/Products/Debug/Pwr.app/Contents/MacOS/Pwr --energy

# Check that panel show/hide detection works
build/Build/Products/Debug/Pwr.app/Contents/MacOS/Pwr --test-visibility
```

Open/close of the panel is logged at debug level:

```bash
/usr/bin/log stream --level debug --predicate 'subsystem == "app.pwr.Pwr"'
```

## License

MIT
