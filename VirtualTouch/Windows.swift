import SwiftUI
import os

// The app's two windows and the menu bar icon that opens them.
//
// Each window is one sheet of the system's glass lying straight on the desktop. That is what
// makes it Liquid Glass: it shows what is behind the window, it follows the Liquid Glass setting
// in System Settings, and it looks the same whether or not the window is in front. A material
// does none of that; it is a blur of the app's own choosing that turns solid when the window is
// not the key one. And glass cannot show through glass, so there is one sheet per window and
// everything on it is plain content.
//
// The windows are made here and not by SwiftUI scenes, because a scene's window brings its own
// background, and because `--snapshot` has to be able to make these very windows.

/// A view on a sheet of glass that fills its window, reporting the size the view wants.
private struct Sheet<Content: View>: View {
    let cornerRadius: CGFloat
    let sizeChanged: (CGSize) -> Void
    let content: Content

    var body: some View {
        content
            .onGeometryChange(for: CGSize.self) { $0.size } action: { sizeChanged($0) }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
            // The glass casts a soft shadow of its own, cut off at this view's rectangle. In a key
            // window on a bright desktop that leaves a pale square behind each round corner, and the
            // window's shadow, drawn around whatever the window shows, comes out square with it.
            // Cut to the sheet's own shape, the corners are empty. With no radius this cuts nothing.
            .clipShape(.rect(cornerRadius: cornerRadius))
            .ignoresSafeArea()
    }
}

extension NSWindow {
    /// Makes the window a sheet of glass with this view on it, as large as the view.
    func install(_ view: some View, cornerRadius: CGFloat) {
        isOpaque = false
        backgroundColor = .clear
        let host = NSHostingView(rootView: Sheet(cornerRadius: cornerRadius, sizeChanged: { [weak self] size in
            DispatchQueue.main.async { self?.fit(size) }      // not in the middle of the layout that measured it
        }, content: view))
        let size = host.fittingSize
        host.sizingOptions = []                               // the window is sized by fit(_:) and by nothing else
        contentView = host
        fit(size)
    }

    /// Makes the window the size of its content without moving its top left corner.
    func fit(_ size: CGSize) {
        let size = NSSize(width: size.width.rounded(.up), height: size.height.rounded(.up))
        guard size.width > 1, size.height > 1, size != frame.size else { return }
        setFrame(NSRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height), display: true)
    }
}

/// The panel under the menu bar icon.
class PanelWindow: NSPanel {
    static let cornerRadius: CGFloat = 24
    var cancelled: () -> Void = {}

    init(_ view: some View) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: ControlPanel.width, height: 120),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .popUpMenu
        // On every Space and over an app that fills the screen, like a menu.
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        // The window's shadow lifts the panel off the desktop. It is drawn around what the window
        // shows, so it is round only because the sheet is cut to its own shape (see `Sheet`).
        hasShadow = true
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        // A menu draws its controls as live ones whether or not it has the keyboard, and so does
        // this: a switch that is on is green, not the grey of a window that is behind another.
        install(view.environment(\.controlActiveState, .key), cornerRadius: Self.cornerRadius)
    }

    // A window without a title bar refuses the keyboard unless it says otherwise, and then the
    // switch could not be reached with Tab and neither ⌘Q nor Esc would do anything.
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { cancelled() }
}

/// The settings window: an ordinary window with its three buttons, made of the same glass.
class SettingsWindow: NSWindow {
    init(_ view: some View) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: SettingsView.width, height: 600),
                   styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        title = String(localized: "Virtual Touch Settings")
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        titlebarSeparatorStyle = .none
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        collectionBehavior = [.moveToActiveSpace]             // it comes to the user, the user is not taken to it
        install(view, cornerRadius: 0)                        // the window cuts its own corners
    }
}

/// Where the windows go.
enum Placement {
    static let gap: CGFloat = 6        // between the menu bar and the panel
    static let margin: CGFloat = 8     // between the panel and the side of the screen

    /// The top left corner of a panel under a menu bar item, kept on the item's screen.
    static func panelTopLeft(under item: NSRect, width: CGFloat, on visible: NSRect) -> NSPoint {
        let x = max(visible.minX + margin, min(item.minX, visible.maxX - margin - width))
        return NSPoint(x: x.rounded(), y: (min(item.minY, visible.maxY) - gap).rounded())
    }

    /// The origin of a window in the middle of a screen, a little above the centre.
    static func centred(_ size: NSSize, on visible: NSRect) -> NSPoint {
        NSPoint(x: (visible.midX - size.width / 2).rounded(),
                y: max(visible.minY, (visible.minY + (visible.height - size.height) * 0.6).rounded()))
    }

    static func selfTest() -> Bool {
        var checks = 0
        var failed: [String] = []
        func check(_ name: String, _ condition: Bool) {
            checks += 1
            if !condition { failed.append(name) }
        }
        let main = NSRect(x: 0, y: 0, width: 1512, height: 944)              // under a menu bar at 944
        let left = NSRect(x: -1920, y: 100, width: 1920, height: 1055)       // a second display to the left
        check("under the item", panelTopLeft(under: NSRect(x: 900, y: 944, width: 34, height: 38), width: 340, on: main) == NSPoint(x: 900, y: 938))
        check("kept off the right edge", panelTopLeft(under: NSRect(x: 1400, y: 944, width: 34, height: 38), width: 340, on: main) == NSPoint(x: 1164, y: 938))
        check("kept off the left edge", panelTopLeft(under: NSRect(x: -1918, y: 1155, width: 34, height: 24), width: 340, on: left) == NSPoint(x: -1912, y: 1149))
        check("on the display that was clicked", panelTopLeft(under: NSRect(x: -700, y: 1155, width: 34, height: 24), width: 340, on: left) == NSPoint(x: -700, y: 1149))
        check("below a menu bar that hangs over the screen", panelTopLeft(under: NSRect(x: 900, y: 950, width: 34, height: 38), width: 340, on: main).y == 938)
        check("settings centred across", centred(NSSize(width: 480, height: 700), on: left).x == -1200)
        check("settings above the middle", centred(NSSize(width: 480, height: 700), on: left).y == 313)
        check("settings taller than the screen", centred(NSSize(width: 480, height: 1400), on: left).y == 100)
        print(failed.isEmpty ? "window placement: \(checks) checks ok" : "window placement FAILED: \(failed.joined(separator: "; "))")
        return failed.isEmpty
    }
}

/// The menu bar icon, the panel it opens and the settings window.
@MainActor
final class MenuBarController: NSObject, NSWindowDelegate {
    private let model: ForwardingModel
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private(set) lazy var panel: PanelWindow = {
        let panel = PanelWindow(ControlPanel(model: model, showSettings: { [weak self] in self?.showSettingsFromPanel() }))
        panel.cancelled = { [weak self] in self?.closePanel() }
        panel.delegate = self
        return panel
    }()
    private var settings: SettingsWindow?
    private var pressMonitor: Any?                // presses in this app, for as long as it runs
    private var watchers: [Any] = []              // presses elsewhere, while the panel is open
    private var observers: [NSObjectProtocol] = []
    private var panelIsOpen = false
    private var panelClosedAt: TimeInterval = 0
    private var shownState: MenuBarState?
    private var shownSpots: [NSPoint] = []        // the fingers the icon shows
    private var spots: [NSPoint] = []             // the fingers on the panel
    /// Where the windows opened and whether the panel got the keyboard: the two things that
    /// depend on the displays and on a real press, and so cannot be tried without them.
    /// `log show --last 5m --predicate 'subsystem == "dev.duma.virtualtouchscreen"'` reads it.
    private let log = Logger(subsystem: "dev.duma.virtualtouchscreen", category: "windows")

    init(model: ForwardingModel) {
        self.model = model
        super.init()
        if let button = item.button {
            // The way in for anything that is not a press of the mouse: VoiceOver, for one.
            button.target = self
            button.action = #selector(togglePanel)
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }
        pressMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
        // Another app coming to the front, or another Space, puts a menu away; so it does this.
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
            MainActor.assumeIsolated { self?.closePanel() }
        })
        observers.append(workspace.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.closePanel() }
        })
        model.touchesChanged = { [weak self] touches in
            guard let self else { return }
            // Diagnostics: `defaults write dev.duma.virtualtouchscreen NoTouchPicture -bool YES` leaves
            // the fingers out of the icon, to measure what drawing them costs. Read as it changes.
            self.spots = UserDefaults.standard.bool(forKey: "NoTouchPicture") ? [] : StatusGlyph.spots(for: touches)
            self.drawIcon()
        }
        followModel()
    }

    /// Keeps the icon and its spoken name in step with the model.
    private func followModel() {
        let (state, text) = withObservationTracking {
            (model.menuBarState, model.statusText)
        } onChange: { [weak self] in
            Task { @MainActor in self?.followModel() }
        }
        if state != .on { spots = [] }
        drawIcon(state)
        item.button?.setAccessibilityLabel(String(localized: "Virtual Touch, \(text)"))
    }

    /// Sets the icon's picture, and only when it would differ from the one that is there.
    private func drawIcon(_ state: MenuBarState? = nil) {
        guard let state = state ?? shownState else { return }
        let fingers = state == .on ? spots : []
        guard state != shownState || fingers != shownSpots else { return }
        shownState = state
        shownSpots = fingers
        item.button?.image = StatusGlyph.image(state, spots: fingers)
        item.button?.appearsDisabled = state == .off          // grey while touch is off
    }

    // MARK: The panel

    /// A press in this app. One on the icon opens or closes the panel, and is kept from the
    /// icon itself: left to follow the press, it would put its highlight out when the press
    /// ends, and the icon stays lit while the panel is open.
    private func handle(_ event: NSEvent) -> NSEvent? {
        if event.type == .keyDown {
            guard event.keyCode == 53, panelIsOpen, panel.isKeyWindow else { return event }       // Esc
            closePanel()
            return nil
        }
        if isMenuBarIcon(event.window) {
            // With ⌘ held the press is the system's: that is how icons are moved along the menu bar.
            guard !event.modifierFlags.contains(.command) else { return event }
            iconPressed(in: event.window)
            return nil
        }
        if event.window !== panel { closePanel() }            // the settings window, say
        return event
    }

    /// The icon's window. With a menu bar on every display the icon may have a window on each,
    /// and this app has no other icon, so any status bar window of the app is it.
    private func isMenuBarIcon(_ window: NSWindow?) -> Bool {
        guard let window else { return false }
        return window === item.button?.window || window.className == "NSStatusBarWindow"
    }

    @objc func togglePanel() {
        iconPressed(in: nil)
    }

    private func iconPressed(in pressed: NSWindow?) {
        if panelIsOpen {
            closePanel()
        } else if ProcessInfo.processInfo.systemUptime - panelClosedAt > 0.25 {
            // Not when this same press has just closed it by taking the keyboard away from it.
            openPanel(under: pressed)
        }
    }

    /// Opens the panel under the icon that was pressed, on that icon's display.
    private func openPanel(under pressed: NSWindow?) {
        guard let button = item.button, let bar = pressed ?? button.window else { return }
        model.tick()                                          // what is true now, not up to two seconds ago
        let anchor = bar.frame
        let visible = (bar.screen ?? NSScreen.main)?.visibleFrame ?? anchor
        panel.setFrameTopLeftPoint(Placement.panelTopLeft(under: anchor, width: panel.frame.width, on: visible))
        panelIsOpen = true
        panel.makeKeyAndOrderFront(nil)
        button.highlight(true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, self.panelIsOpen else { return }
            self.log.notice("panel open under the icon at \(NSStringFromRect(anchor), privacy: .public) on \(self.panel.screen?.localizedName ?? "no screen", privacy: .public); has the keyboard: \(self.panel.isKeyWindow, privacy: .public)")
        }
        // A press or a touch in another app, on the desktop or on the rest of the menu bar.
        // Losing the keyboard closes the panel as well (windowDidResignKey), and so does
        // another app coming to the front; none of the three is relied on alone.
        if let watcher = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .directTouch],
                                                           handler: { [weak self] _ in self?.closePanel() }) {
            watchers.append(watcher)
        }
    }

    func closePanel() {
        guard panelIsOpen else { return }
        panelIsOpen = false
        panelClosedAt = ProcessInfo.processInfo.systemUptime
        watchers.forEach(NSEvent.removeMonitor)
        watchers.removeAll()
        panel.orderOut(nil)
        item.button?.highlight(false)
    }

    /// Something else took the keyboard: another window was clicked or touched.
    func windowDidResignKey(_ notification: Notification) {
        if notification.object as? NSWindow === panel { closePanel() }
    }

    // MARK: The settings window

    private func showSettingsFromPanel() {
        let screen = panel.screen                             // the display whose menu bar was used
        closePanel()
        showSettings(on: screen)
    }

    /// Brings the settings window to the front. Asked for from the panel, it comes to the
    /// display the panel was on; asked for any other way, it stays where it is.
    func showSettings(on screen: NSScreen? = nil) {
        let window: SettingsWindow
        if let settings {
            window = settings
            if let screen, window.screen != screen {
                window.setFrameOrigin(Placement.centred(window.frame.size, on: screen.visibleFrame))
            }
        } else {
            window = SettingsWindow(SettingsView(model: model))
            settings = window
            if let screen = screen ?? NSScreen.main {
                window.setFrameOrigin(Placement.centred(window.frame.size, on: screen.visibleFrame))
            }
        }
        model.refreshLoginItem()
        model.tick()
        if window.isMiniaturized { window.deminiaturize(nil) }
        // Without a Dock icon the app is not in front, and its window would open behind
        // whatever is.
        NSApplication.shared.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        log.notice("settings asked for on \(screen?.localizedName ?? "no particular screen", privacy: .public), shown on \(window.screen?.localizedName ?? "no screen", privacy: .public)")
    }
}

/// The app itself: no Dock icon, one menu bar icon. While the settings window is in front the
/// menu bar is the app's, so there are the few menus a window expects.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model: ForwardingModel
    private(set) var menuBar: MenuBarController?

    init(model: ForwardingModel) {
        self.model = model
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        menuBar = MenuBarController(model: model)
        NSApplication.shared.mainMenu = mainMenu()
    }

    /// Opened again while it is running, from Finder or Spotlight: show that it is there.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        menuBar?.showSettings()
        return false
    }

    @objc private func showSettings(_ sender: Any?) {
        menuBar?.showSettings()
    }

    private func mainMenu() -> NSMenu {
        let app = NSMenu()
        app.addItem(withTitle: String(localized: "Settings…"), action: #selector(showSettings(_:)), keyEquivalent: ",").target = self
        app.addItem(.separator())
        app.addItem(withTitle: String(localized: "Quit Virtual Touch"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let window = NSMenu(title: String(localized: "Window"))
        window.addItem(withTitle: String(localized: "Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: String(localized: "Close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let main = NSMenu()
        for menu in [app, window] {
            let item = NSMenuItem()
            item.submenu = menu
            main.addItem(item)
        }
        NSApplication.shared.windowsMenu = window
        return main
    }
}
