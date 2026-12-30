# PanicButton

A lightweight macOS menu bar app that immediately force quits all currently open applications when clicked, with a Settings window to manage excluded applications.

## Usage

- **Press and hold** the menu bar icon (`exclamationmark.octagon.fill`) for 2 seconds (adjustable from `0s` for instant click up to `5.0s` in Settings) to force quit every currently open regular application that is not excluded. Release early to cancel.
- Every panic also **closes all Finder windows**, even if Finder is excluded. macOS asks once for permission to control Finder; if you decline, enable it under **System Settings → Privacy & Security → Automation**.
- **Right-click** (or Control-click / Option-click) the menu bar icon to open the menu with **Force Quit All Apps**, **Settings…**, and **Quit PanicButton**.
- You can also reopen `PanicButton.app` while it is already running to bring up the **Settings** window.

## Settings

- **Currently Open Applications**: Exclude any running app with one click or by dragging it into **Excluded Applications**.
- **Excluded Applications**: Drag apps back to **Currently Open Applications** to remove them, drop `.app` bundles from Finder directly onto the list, add any installed `.app` via **Add App…**, remove individual apps, or clear all excluded apps.
- **Hold Duration**: Slide from `0s (Instant)` up to `5.0 s` in `0.5 s` increments.

## Build & Run

```bash
chmod +x build.sh
./build.sh
open build/PanicButton.app
```

To run the unit tests:

```bash
swift test
```
