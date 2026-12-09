# Virtual Touch

**Native touch for an external touchscreen on macOS 27.**

Virtual Touch is a small menu bar app. It takes the raw touch reports of a USB touchscreen and hands them to a virtual touchscreen that macOS accepts as a real one, bound to the display you choose. Your fingers then work the way they do on a display macOS supports out of the box: taps, scrolling, pinching, system gestures, the Dock and Mission Control. There is no mouse emulation involved.

<p align="center">
  <img src="docs/panel-ready.png" width="377" alt="The Virtual Touch panel under its menu bar icon: a touchscreen and a display are chosen and the Start button is ready">
  <img src="docs/panel-active.png" width="377" alt="The same panel while it is forwarding touch: the status reads Active and the button reads Stop">
</p>

> [!WARNING]
> Experimental. The app feeds data straight to the window server, and unexpected data there can end your login session. Save your work before the first start.

## Why it is needed

macOS 27 treats a HID touchscreen as native touch only when the device says which display it belongs to. Many third-party panels do not. With an ELO ET2770L, for example, macOS logs `digitizer service has no usable displayUUID property` and the panel only works as a mouse.

Virtual Touch fills that gap from user space, without a driver or a kernel extension.

## How it works

```mermaid
flowchart LR
    panel["USB touchscreen"] -- "raw HID reports" --> app["Virtual Touch"]
    app -- "reshaped reports" --> virtual["Virtual HID touchscreen<br/>with displayUUID"]
    virtual --> macos["macOS native touch"]
```

1. **Binding to a display.** The app seizes the real panel and creates a virtual HID device that carries the panel's own touchscreen report descriptor plus a `displayUUID` property. That property is what lets macOS bind the touchscreen to a display.
2. **Multi-input mode.** Windows-style panels power up as a mouse. The app switches the panel to multi-input mode so that it sends real touch reports.
3. **No phantom fingers.** Some panels leave the finger slots beyond the contact count zeroed. macOS reads a zeroed slot as "finger 0, lifted", which froze three- and four-finger gestures half-way. Unused slots are given identifiers that no touching finger uses.
4. **A hand of fingers.** The Dock, which also draws Mission Control, ignores every touch event that is not shaped as a hand containing fingers. The system's generic driver only produces that shape when the panel reports a Confidence field and more than one finger. The app therefore adds In Range and Confidence to the virtual device's descriptor and reports one extra contact that stays in range but never touches. macOS never turns that contact into a touch.

## What works

Confirmed on an ELO ET2770L.

With the current build, on the macOS 27.3 beta:

- taps and scrolling
- tapping and holding Dock icons, tapping windows and spaces in Mission Control
- system gestures: switching spaces with three or four fingers, opening Mission Control, revealing the Dock from the screen edge

With earlier builds, not rechecked since the reports were reshaped for the Dock:

- the touch-adapted interface: window buttons and menus grow under a finger (27.3 beta)
- long press for context menus, pinch to zoom, dragging windows by the title bar (27.2.1)

Other panels should work when they expose a standard HID Touch Screen collection with a Tip Switch and a Contact Identifier per finger and a Contact Count. None has been tried yet.

## Requirements

- macOS 27. Tested on 27.2.1 and the 27.3 beta.
- Xcode with the macOS 26 SDK or later.
- An Apple Developer team that has the HID Virtual Device capability (`com.apple.developer.hid.virtual.device`), enabled for the app's App ID under Certificates, Identifiers & Profiles.
- The Accessibility permission for the app. macOS asks for it before a virtual HID device may be created.

## Building

Set your own team and bundle identifier in the project first, then:

```bash
xcodebuild -project VirtualTouch.xcodeproj -target VirtualTouch -configuration Debug SYMROOT="$PWD/build/Products" OBJROOT="$PWD/build/Intermediates" -allowProvisioningUpdates build
```

```bash
open build/Products/Debug/VirtualTouch.app
```

Start the app with `open` or from Finder, not by running the binary from a shell: the permission is checked for the process that launched it. Keep the app outside `/tmp`, otherwise System Settings cannot list it.

## Using

1. Quit [Touch Up](https://github.com/shueber/Touch-Up) if it is running. Both apps need the panel for themselves, and Virtual Touch offers to quit it for you.
2. Click the hand icon in the menu bar and choose the touchscreen and the display it sits on.
3. Click **Start**. On the first start, allow Virtual Touch under Privacy & Security → Accessibility.

**Stop** removes the virtual touchscreen and gives the panel back to the system. Forwarding is also meant to stop on its own when the panel is unplugged; that path has not been retested with a real unplug since it was last fixed.

## Self-test

The parser and the report reshaping are checked against descriptors captured from real hardware:

```bash
build/Products/Debug/VirtualTouch.app/Contents/MacOS/VirtualTouch --selftest Fixtures/elo-et2770l-full.hex Fixtures/elo-et2770l-touchscreen.hex Fixtures/elo-et2770l-hand.hex
```

## Diagnostics

Both settings are read when you click Start. Their domain is the app's bundle identifier, so use your own if you changed it.

| Setting | Effect |
| --- | --- |
| `defaults write dev.duma.virtualtouchscreen ReportDumpPath <file>` | Records the panel's raw reports to a file. It grows by about 20 KB per second, so delete the key afterwards. |
| `defaults write dev.duma.virtualtouchscreen PlainReports -bool YES` | Passes the panel's descriptor and reports on unchanged, without the hand shape. The Dock then ignores touch. |

Started with arguments, the binary runs the original command-line experiment in `LegacyCLI.m`. Its `data` variant passes `displayUUID` as raw data, which crashes the window server. Do not use it on a session you care about.

## Known limits

- Only one panel has been tested.
- The app relies on how macOS 27 builds and filters touch events today. A system update can change that.
- Nothing is installed permanently: touch is native only while the app is running and started.

## Background

Virtual Touch grew out of work on [Touch Up](https://github.com/shueber/Touch-Up), which makes touchscreens usable on macOS by turning touches into pointer events. Virtual Touch takes the other route and lets macOS handle the touches itself.
