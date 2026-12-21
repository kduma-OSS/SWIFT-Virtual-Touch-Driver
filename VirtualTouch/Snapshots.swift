import SwiftUI

/// `--snapshot <folder> [desktop]` photographs the menu bar panel and the settings window in
/// each of their states into PNG files, without touching a device, a preference or the login
/// item. It exists so the look can be judged without running the app.
///
/// These are the app's own windows, not copies. Each is put far off every screen on top of a
/// second window that plays the desktop, and the window server is asked for the two together;
/// so the glass is the real thing and shows what is behind the window. It follows the Liquid
/// Glass setting too: `-NSGlassTintAmount 0` or `1` after the other arguments picks an end of
/// it, and the file names say which was used.
///
/// The desktop is painted, bright and dark; with `desktop` there is also the picture each
/// display has now. A window off screen is never the one in front, so these are pictures of
/// windows that are not: the glass is the same either way, but a switch that is on is drawn in
/// its inactive grey, and so are the window's three buttons.
@MainActor
func writeSnapshots(to folder: String, options: [String]) -> Int32 {
    let directory = URL(fileURLWithPath: folder, isDirectory: true)
    do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    } catch {
        print("snapshot: cannot create \(folder): \(error.localizedDescription)"); return 2
    }
    let application = NSApplication.shared
    application.setActivationPolicy(.accessory)

    var ready = TouchConditions()
    ready.hasPanelChoice = true; ready.panelIsConnected = true
    ready.hasDisplayChoice = true; ready.displayIsConnected = true
    func conditions(_ change: (inout TouchConditions) -> Void) -> TouchConditions {
        var conditions = ready
        change(&conditions)
        return conditions
    }
    let on = conditions { $0.wantsTouch = true; $0.isRunning = true }

    let panels: [(String, ForwardingModel)] = [
        ("panel-off", ForwardingModel(showing: ready)),
        ("panel-on", ForwardingModel(showing: on)),
        ("panel-waiting", ForwardingModel(showing: conditions { $0.wantsTouch = true; $0.panelIsConnected = false })),
        ("panel-permission", ForwardingModel(showing: conditions { $0.wantsTouch = true; $0.hasAccess = false })),
        ("panel-input-monitoring", ForwardingModel(showing: conditions { $0.wantsTouch = true; $0.failure = VTForwarder.inputMonitoringDeniedReason },
                                                   inputMonitoring: .denied)),
        ("panel-touch-up", ForwardingModel(showing: conditions { $0.wantsTouch = true; $0.touchUpIsRunning = true })),
        ("panel-held-back", ForwardingModel(showing: ready, heldBack: true)),
        ("panel-failed", ForwardingModel(showing: conditions { $0.wantsTouch = true; $0.failure = "The touchscreen is in use by another app." })),
        ("panel-first-run", ForwardingModel(showing: TouchConditions())),
    ]
    let settings: [(String, ForwardingModel)] = [
        ("settings-on", ForwardingModel(showing: on, forwardedCount: 9310, turnsOnAutomatically: true, opensAtLogin: true)),
        ("settings-off", ForwardingModel(showing: conditions { $0.hasAccess = false; $0.panelIsConnected = false })),
    ]
    let glass = UserDefaults.standard.double(forKey: "NSGlassTintAmount") >= 0.5 ? "tinted" : "clear"
    var backdrops = [Backdrop(name: "bright", picture: nil), Backdrop(name: "dark", picture: nil)]
    if options.contains("desktop") { backdrops += Backdrop.desktopPictures() }
    // A plain white desktop shows the edge of a window and its shadow as nothing else does.
    if options.contains("plain") { backdrops = [Backdrop(name: "white", picture: nil)] }

    var failures = 0
    func save(_ bitmap: NSBitmapImageRep?, _ name: String) {
        guard let data = bitmap?.representation(using: .png, properties: [:]),
              (try? data.write(to: directory.appendingPathComponent(name + ".png"))) != nil else { failures += 1; return }
    }
    for backdrop in backdrops {
        for dark in [false, true] {
            let suffix = "-\(backdrop.name)\(dark ? "-dark" : "")-\(glass)"
            for (name, model) in panels {
                let window = PanelWindow(ControlPanel(model: model, showSettings: {}))
                save(photograph(window, over: backdrop, dark: dark, showing: .top), name + suffix)
            }
            for (name, model) in settings {
                let window = StagedSettings(SettingsView(model: model))
                save(photograph(window, over: backdrop, dark: dark, showing: .center), name + suffix)
            }
        }
    }
    // The menu bar icon, at its real size and enlarged.
    let oneFinger = [CGPoint(x: 0.25, y: 0.7)]
    let hand = [CGPoint(x: 0, y: 0), CGPoint(x: 0.45, y: 0.5), CGPoint(x: 0.5, y: 0.2), CGPoint(x: 0.7, y: 0.4), CGPoint(x: 1, y: 1)]
    let glyphs: [(String, MenuBarState, [CGPoint])] = [("off", .off, []), ("on", .on, []), ("attention", .attention, []),
                                                       ("touch-one", .on, oneFinger), ("touch-five", .on, hand)]
    for (name, state, touches) in glyphs {
        let glyph = Image(nsImage: StatusGlyph.image(state, spots: StatusGlyph.spots(for: touches))).renderingMode(.template).interpolation(.high)
        let small = glyph.foregroundStyle(.primary).padding(4).background(Color(nsColor: .windowBackgroundColor))
        let large = glyph.resizable().frame(width: 160, height: 144).foregroundStyle(.primary).padding(12)
            .background(Color(nsColor: .windowBackgroundColor))
        save(drawing(of: small), "glyph-\(name)")
        save(drawing(of: large), "glyph-\(name)-large")
    }
    print(failures == 0 ? "snapshot: wrote the pictures to \(folder), glass \(glass)" : "snapshot: \(failures) pictures FAILED")
    return failures == 0 ? 0 : 1
}

/// `--exercise-menu` starts the app as it starts for real, except with a made-up model: the
/// menu bar icon is up for a few seconds. It opens and closes the panel the ways a user would
/// and says whether each step did what it should. The presses are events handed to this app alone; the pointer is not moved and
/// nothing is pressed on the screen. That is also its limit: the system gives a panel the
/// keyboard after a real press, so whether it has it is told here and not judged.
@MainActor
func exerciseMenuBar() -> Int32 {
    let application = NSApplication.shared
    application.setActivationPolicy(.accessory)
    var waiting = TouchConditions()
    waiting.hasPanelChoice = true; waiting.hasDisplayChoice = true; waiting.displayIsConnected = true; waiting.wantsTouch = true
    let delegate = AppDelegate(model: ForwardingModel(showing: waiting))
    application.delegate = delegate
    application.finishLaunching()                             // tells the delegate, which puts the icon up
    // Handing out events as the running app does.
    func wait(_ seconds: TimeInterval) {
        let end = Date().addingTimeInterval(seconds)
        while let event = application.nextEvent(matching: .any, until: end, inMode: .default, dequeue: true) {
            application.sendEvent(event)
        }
    }
    var failed: [String] = []
    func check(_ name: String, _ condition: Bool) {
        print("  \(condition ? "ok   " : "WRONG") \(name)")
        if !condition { failed.append(name) }
    }
    // A window follows its content: one whose content grows after it is shown, far off screen.
    let growing = PanelWindow(Growing())
    growing.setFrameTopLeftPoint(NSPoint(x: -30000, y: -30000))
    growing.orderFrontRegardless()
    wait(0.5)
    check("a window grows with its content and keeps its top edge", growing.frame.height == 300 && growing.frame.maxY == -30000)
    growing.orderOut(nil)

    guard let controller = delegate.menuBar, let button = controller.item.button, let bar = button.window else {
        print("exercise: no menu bar icon"); return 1
    }
    check("the app has its menus", application.mainMenu?.items.count == 2)
    func press(_ window: NSWindow, key: UInt16? = nil) {
        let event = key.map {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                             windowNumber: window.windowNumber, context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}",
                             isARepeat: false, keyCode: $0)
        } ?? NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 5, y: 5), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        if let event { application.postEvent(event, atStart: false) }
    }
    let anchor = bar.frame
    let visible = (bar.screen ?? NSScreen.main)?.visibleFrame ?? .zero
    print("displays: " + NSScreen.screens.map { "\($0.localizedName) \($0.frame)" }.joined(separator: "; "))
    print("this app's windows: " + application.windows.map { "\($0.className) \($0.frame) on \($0.screen?.localizedName ?? "no screen")" }.joined(separator: "; "))
    print("icon \(anchor) on a screen whose usable part is \(visible); image \(button.image?.size ?? .zero), spoken \"\(button.accessibilityLabel() ?? "")\"")
    let waitingText = String(localized: "Waiting for the touchscreen")
    check("the icon has its picture and its spoken name", button.image != nil && button.accessibilityLabel() == String(localized: "Virtual Touch, \(waitingText)"))

    press(bar)
    wait(0.3)
    let panel = controller.panel
    let expected = Placement.panelTopLeft(under: anchor, width: panel.frame.width, on: visible)
    print("panel \(panel.frame), level \(panel.level.rawValue), content \(panel.contentView?.frame.size ?? .zero), can have the keyboard \(panel.canBecomeKey), has it now \(panel.isKeyWindow)")
    check("a press on the icon opens the panel", panel.isVisible)
    check("the icon stays lit", button.isHighlighted)
    check("under the icon, on its screen", NSPoint(x: panel.frame.minX, y: panel.frame.maxY) == expected && visible.contains(panel.frame))
    check("as wide as its content and no shorter than a row", panel.frame.width == ControlPanel.width && panel.frame.height > 80)
    check("the app did not come to the front", !application.isActive)
    let top = panel.frame.maxY
    panel.fit(CGSize(width: panel.frame.width, height: panel.frame.height + 60))
    check("growing keeps the top edge", panel.frame.maxY == top)
    panel.fit(CGSize(width: panel.frame.width, height: panel.frame.height - 60))

    press(bar)
    wait(0.15)
    check("a second press closes it", !panel.isVisible && !button.isHighlighted)
    press(bar)
    wait(0.1)
    check("a press straight after does not bounce it open", !panel.isVisible)
    wait(0.3)
    press(bar)
    wait(0.25)
    check("a later press opens it again", panel.isVisible)
    panel.cancelOperation(nil)
    wait(0.1)
    check("Esc, once the panel has the keyboard, closes it", !panel.isVisible)
    wait(0.3)
    controller.togglePanel()
    wait(0.2)
    check("the icon's own action opens it too", panel.isVisible)
    panel.resignKey()
    wait(0.1)
    check("losing the keyboard closes it", !panel.isVisible)
    print(failed.isEmpty ? "menu bar exercise passed" : "menu bar exercise FAILED: \(failed.joined(separator: "; "))")
    return failed.isEmpty ? 0 : 1
}

/// Something that gets taller a moment after it appears, as the panel does when a warning does.
private struct Growing: View {
    @State private var tall = false

    var body: some View {
        Color.clear
            .frame(width: 200, height: tall ? 300 : 100)
            .task {
                try? await Task.sleep(for: .milliseconds(150))
                tall = true
            }
    }
}

// MARK: - Windows that stay off screen

/// The settings window, except that it stays where it is put. A window with a title bar is
/// otherwise pulled back onto a display.
private final class StagedSettings: SettingsWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// What a window is photographed on.
private struct Backdrop {
    let name: String
    let picture: NSImage?                                     // nil: painted

    @MainActor
    static func desktopPictures() -> [Backdrop] {
        var seen = Set<URL>()
        var result: [Backdrop] = []
        for screen in NSScreen.screens {
            guard let url = NSWorkspace.shared.desktopImageURL(for: screen), seen.insert(url).inserted,
                  let image = NSImage(contentsOf: url) else { continue }
            result.append(Backdrop(name: "desktop\(result.count + 1)", picture: image))
        }
        return result
    }

    /// The part of the desktop behind a window: the top of it for the panel, the middle for the
    /// settings window, at the size it has on a display.
    @MainActor @ViewBuilder
    func view(size: CGSize, showing alignment: Alignment) -> some View {
        if let picture {
            let screen = NSScreen.main?.frame.size ?? CGSize(width: 1512, height: 982)
            Image(nsImage: picture)
                .resizable()
                .scaledToFill()
                .frame(width: screen.width, height: screen.height)
                .frame(width: size.width, height: size.height, alignment: alignment)
                .clipped()
        } else if name == "white" {
            Color.white
        } else {
            PaintedDesktop(bright: name == "bright")
        }
    }
}

/// A busy desktop picture: a bright leafy one and a dark one, the two cases where text on glass
/// is hardest to read. Painted, and the same on every run.
private struct PaintedDesktop: View {
    let bright: Bool

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)),
                         with: .linearGradient(Gradient(colors: bright ? [Color(red: 0.36, green: 0.62, blue: 0.24), Color(red: 0.86, green: 0.83, blue: 0.42)]
                                                                       : [Color(red: 0.04, green: 0.05, blue: 0.14), Color(red: 0.18, green: 0.07, blue: 0.26)]),
                                               startPoint: .zero, endPoint: CGPoint(x: size.width, y: size.height)))
            var seed: UInt64 = 0x5EED
            func next() -> CGFloat {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                return CGFloat((seed >> 33) % 10_000) / 10_000
            }
            for _ in 0..<90 {
                let length = 30 + next() * 110, width = 5 + next() * 16
                let centre = CGPoint(x: next() * size.width, y: next() * size.height)
                let colour: Color = bright
                    ? Color(hue: 0.20 + next() * 0.16, saturation: 0.5 + next() * 0.4, brightness: 0.25 + next() * 0.7)
                    : Color(hue: 0.60 + next() * 0.22, saturation: 0.5 + next() * 0.4, brightness: 0.08 + next() * 0.55)
                var leaf = context
                leaf.translateBy(x: centre.x, y: centre.y)
                leaf.rotate(by: .degrees(next() * 180))
                leaf.fill(Path(ellipseIn: CGRect(x: -length / 2, y: -width / 2, width: length, height: width)), with: .color(colour))
            }
        }
    }
}

// MARK: - Photographing

/// One of the app's windows on a piece of desktop, as the window server composes the two.
/// A process may photograph its own windows without the Screen Recording permission. The call
/// is an old one that the current SDK no longer declares, so it is looked up by name.
@MainActor
private func photograph(_ window: NSWindow, over backdrop: Backdrop, dark: Bool, showing alignment: Alignment) -> NSBitmapImageRep? {
    typealias Compose = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImageFromArray") else { return nil }
    let compose = unsafeBitCast(symbol, to: Compose.self)
    let margin: CGFloat = 40
    let corner = NSPoint(x: -30000 + margin, y: -30000 + margin)     // far off every screen; nothing draws in a hidden window

    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.setFrameOrigin(corner)
    window.orderFrontRegardless()
    RunLoop.current.run(until: Date().addingTimeInterval(0.12))     // the first layout tells the window its size
    window.setFrameOrigin(corner)

    let frame = window.frame.insetBy(dx: -margin, dy: -margin)
    let desktop = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    desktop.isReleasedWhenClosed = false
    desktop.hasShadow = false
    desktop.contentView = NSHostingView(rootView: backdrop.view(size: frame.size, showing: alignment))
    desktop.setFrame(frame, display: true)
    desktop.orderFrontRegardless()
    window.order(.above, relativeTo: desktop.windowNumber)
    RunLoop.current.run(until: Date().addingTimeInterval(0.3))
    defer { window.orderOut(nil); desktop.orderOut(nil) }

    var numbers: [UnsafeRawPointer?] = [UnsafeRawPointer(bitPattern: UInt(window.windowNumber)),
                                        UnsafeRawPointer(bitPattern: UInt(desktop.windowNumber))]
    guard let list = CFArrayCreate(nil, &numbers, numbers.count, nil),
          let image = compose(.null, list, 1 << 3)?.takeRetainedValue(), image.width > 1 else { return nil }   // 1 << 3: at the display's resolution
    return NSBitmapImageRep(cgImage: image)
}

/// A view drawn by the app itself, flat. Enough for the menu bar icon, which has no glass.
@MainActor
private func drawing(of view: some View) -> NSBitmapImageRep? {
    let host = NSHostingView(rootView: view)
    host.frame = NSRect(origin: .zero, size: host.fittingSize)
    host.layoutSubtreeIfNeeded()
    let bounds = host.bounds
    guard bounds.width > 0, bounds.height > 0,
          let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * 2), pixelsHigh: Int(bounds.height * 2),
                                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
    bitmap.size = bounds.size
    host.cacheDisplay(in: bounds, to: bitmap)
    return bitmap
}
