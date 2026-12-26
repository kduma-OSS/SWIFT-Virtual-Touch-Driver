<img src="docs/icon.png" width="96" align="right" alt="The Virtual Touch app icon: a display with a green touch point on it">

# Virtual Touch

**Native touch for an external touchscreen on macOS 27.**

Virtual Touch is a small menu bar app. It takes the raw touch reports of a USB touchscreen and hands them to a virtual touchscreen that macOS accepts as a real one, bound to the display you choose. Your fingers then work the way they do on a display macOS supports out of the box: taps, scrolling, pinching, system gestures, the Dock and Mission Control. There is no mouse emulation involved.

<p align="center">
  <img src="docs/panel-on.png" width="260" alt="The Virtual Touch panel under its menu bar icon while touch is on: a green badge, the display's name, the line Touch is on, and the switch turned on">
  <img src="docs/panel-off.png" width="260" alt="The same panel with touch off: a grey badge, the line Touch is off, and the switch turned off">
  <img src="docs/panel-waiting.png" width="260" alt="The same panel after the touchscreen was unplugged: an orange badge with an exclamation mark, the line Waiting for the touchscreen, and the switch still on">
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
- A permission for the app, under System Settings → Privacy & Security. macOS checks two things: one before a virtual HID device may be created, and **Input Monitoring** before the app may take the touchscreen for itself.
  - The first has a list called **System & App Protection Override** on macOS 27.3, **Device Control and Data Access** on 27.0 to 27.2, and **Accessibility** before that.
  - On macOS 27.3, allowing the app in that list answered the Input Monitoring check as well. Only when Input Monitoring held an entry of its own for the app, switched off, did the app have to be allowed there too. macOS makes such an entry by itself when the app reaches for the touchscreen while it is not allowed, for instance after its entry in the first list was removed while it was running.

## Building

Set your own team and bundle identifier in the project first, then:

```bash
xcodebuild -project VirtualTouch.xcodeproj -target VirtualTouch -configuration Debug SYMROOT="$PWD/build/Products" OBJROOT="$PWD/build/Intermediates" -allowProvisioningUpdates build
```

```bash
open build/Products/Debug/VirtualTouch.app
```

Start the app with `open` or from Finder, not by running the binary from a shell: the permission is checked for the process that launched it. Keep the app outside `/tmp`, otherwise System Settings cannot list it.

Keep one copy of the app on the Mac. On macOS 27.3 a second build with the same bundle identifier, later deleted, made the app's row disappear from both lists in System Settings while the permissions themselves kept working.

## Using

1. Quit [Touch Up](https://github.com/shueber/Touch-Up) if it is running. Both apps need the panel for themselves, and Virtual Touch offers to quit it for you.
2. Click the screen icon in the menu bar and open **Settings…**. Check the touchscreen and the display it sits on. An external display is chosen for you when there is one.
3. Turn the switch in the panel on. The first time, the panel says which permission is missing and opens its list. On macOS 27.3 it is given by adding the app with **+** and choosing **Override System Protections**. The narrower **Choose Apps** is not enough: with it macOS refused the check and no touchscreen was created. After allowing it, quit Virtual Touch and open it again: it only sees a permission that was there when it started. If the panel then names Input Monitoring, allow the app in that list as well.

<p align="center">
  <img src="docs/settings.png" width="420" alt="The Settings window while touch is on: pickers for the touchscreen and the display, switches for opening at login and turning touch on automatically, and a diagnostics section with the state of the permissions and the number of reports passed on">
</p>

Turning the switch off removes the virtual touchscreen and gives the panel back to the system.

The switch is what you asked for; the line under the display's name says what is happening. When the touchscreen is unplugged while touch is on, the app waits for it and turns touch back on a few seconds after it returns. The menu bar icon is a screen: greyed out while touch is off, and with an exclamation mark when something needs you: a missing permission, a touchscreen that is not there, Touch Up in the way. While touch is on, a dot shows in it roughly where each finger is on the touchscreen.

### Starting by itself

Settings has two switches for this, both off by default:

- **Open at login** adds the app to your login items.
- **Turn touch on automatically** turns touch on when the app opens and when the touchscreen is connected.

Because a bad start can end the login session, the app leaves a marker on disk before it creates the virtual touchscreen and removes it when touch goes off again. If it finds the marker at launch, the last session ended while touch was on. It then leaves touch off and says so, until you turn it on by hand.

Starting at login, waiting for an unplugged touchscreen and holding back after an unexpected end are new, and have not been run through a real login, a real unplug or a real crash yet.

## Self-test

The parser and the report reshaping are checked against descriptors captured from real hardware:

```bash
build/Products/Debug/VirtualTouch.app/Contents/MacOS/VirtualTouch --selftest Fixtures/elo-et2770l-full.hex Fixtures/elo-et2770l-touchscreen.hex Fixtures/elo-et2770l-hand.hex
```

## Diagnostics

Settings shows how many reports have been passed on since touch was turned on, which tells a touchscreen that sends nothing from one that macOS ignores. Two more settings are read each time touch is turned on. Their domain is the app's bundle identifier, so use your own if you changed it.

| Setting | Effect |
| --- | --- |
| `defaults write dev.duma.virtualtouchscreen ReportDumpPath <file>` | Records the panel's raw reports to a file. It grows by about 20 KB per second, so delete the key afterwards. |
| `defaults write dev.duma.virtualtouchscreen PlainReports -bool YES` | Passes the panel's descriptor and reports on unchanged, without the hand shape. The Dock then ignores touch. |
| `defaults write dev.duma.virtualtouchscreen NoTouchPicture -bool YES` | Leaves the fingers out of the menu bar icon, to measure what drawing them costs. Takes effect at once, without reopening the app. |

`VirtualTouch --snapshot <folder>` photographs the panel and the settings window in each of their states into PNG files, without touching a device or a preference. They are the app's own windows on a painted desktop, so the glass in them is real; add `desktop` to photograph them on your desktop picture as well, and `-NSGlassTintAmount 0` or `1` to pick an end of the Liquid Glass setting. The windows are not in front while they are photographed, so a switch that is on is drawn grey.

## Known limits

- Only one panel has been tested.
- The app relies on how macOS 27 builds and filters touch events today. A system update can change that.
- Nothing is installed permanently: touch is native only while the app is running and started.

## Background

Virtual Touch grew out of work on [Touch Up](https://github.com/shueber/Touch-Up), which makes touchscreens usable on macOS by turning touches into pointer events. Virtual Touch takes the other route and lets macOS handle the touches itself.

## License

Copyright © 2026 Krystian Duma

Virtual Touch is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version. Anyone who distributes a modified version, as source or as a built app, has to make its source available under the same license.

Virtual Touch is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the [GNU General Public License](LICENSE) for more details.
