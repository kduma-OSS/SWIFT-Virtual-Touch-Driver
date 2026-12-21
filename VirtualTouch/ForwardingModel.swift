import AppKit
import Observation
import ServiceManagement

/// A touchscreen or a display the user can pick. One that was picked earlier stays in the list
/// while it is unplugged, so the app can wait for it instead of jumping to something else.
struct Choice: Identifiable, Hashable {
    let id: String          // for a display, its UUID, which is what macOS matches the touchscreen against
    let name: String
    var isConnected = true
}

/// The one thing the panel asks the user to do or to know about.
struct Notice: Equatable {
    enum Action: Equatable {
        case openPostEventSettings, openInputMonitoringSettings, quitTouchUp, openSettings
    }
    let text: String
    var isError = false
    var action: Action?
}

/// The two lists under Privacy & Security that the app has to be allowed in.
enum PrivacyList {
    /// Checked before the app may open the real touchscreen for itself alone.
    static var inputMonitoring: String { String(localized: "Input Monitoring") }

    /// Checked before the app may create the virtual touchscreen. The list has had three names.
    static var postEvent: String {
        if #available(macOS 27.3, *) { return String(localized: "System & App Protection Override") }
        if #available(macOS 27.0, *) { return String(localized: "Device Control and Data Access") }
        return String(localized: "Accessibility")
    }
}

@MainActor
@Observable
final class ForwardingModel {
    static let touchUpBundleIdentifier = "de.schafe.Touch-Up"

    private(set) var panelChoices: [Choice] = []
    private(set) var displayChoices: [Choice] = []
    private(set) var selectedPanelID: String?
    private(set) var selectedDisplayID: String?

    /// What the user asked for with the switch. Whether touch is actually on is `isRunning`;
    /// the two differ while the app waits for a touchscreen, a display or a permission.
    private(set) var wantsTouch = false
    private(set) var isRunning = false
    private(set) var forwardedCount = 0
    private(set) var droppedCount = 0
    private(set) var failure: String?
    private(set) var hasAccess = false
    /// The second consent. It does not hold touch back by itself: a start that the system
    /// refuses fails and says why, and a refusal that is already known is said beforehand.
    private(set) var inputMonitoring = VTConsent.allowed
    private(set) var touchUpIsRunning = false
    /// The last session did not end cleanly, so nothing starts by itself until the user turns
    /// touch on by hand.
    private(set) var heldBack = false

    private(set) var turnsOnAutomatically = false
    private(set) var opensAtLogin = false
    private(set) var loginItemNote: String?

    @ObservationIgnored private let isLive: Bool            // false for the pictures made by --snapshot
    @ObservationIgnored private let forwarder: VTForwarder?
    @ObservationIgnored private var panels: [VTPanel] = []
    @ObservationIgnored private var panelWasConnected: Bool?
    @ObservationIgnored private var readySince: Date?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var signalSources: [DispatchSourceSignal] = []
    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private let marker = SessionMarker.live
    @ObservationIgnored private var rememberedPanelName: String?
    @ObservationIgnored private var rememberedDisplayName: String?
    @ObservationIgnored private var activity: NSObjectProtocol?
    /// Where fingers touch the panel, each coordinate from 0 to 1, told as they move. It goes
    /// straight to the menu bar icon: kept as an observed value, it would redraw every view
    /// many times a second.
    @ObservationIgnored var touchesChanged: (([CGPoint]) -> Void)?

    init() {
        isLive = true
        forwarder = VTForwarder()
        selectedPanelID = defaults.string(forKey: "panel")
        selectedDisplayID = defaults.string(forKey: "display")
        turnsOnAutomatically = defaults.bool(forKey: "turnsOnAutomatically")
        rememberedPanelName = defaults.string(forKey: "panelName")
        rememberedDisplayName = defaults.string(forKey: "displayName")

        let lastSessionEndedUnexpectedly = marker.exists
        heldBack = lastSessionEndedUnexpectedly && turnsOnAutomatically
        if lastSessionEndedUnexpectedly && !heldBack { marker.clear() }   // nothing to hold back
        wantsTouch = TouchDecision.wantsTouchAtLaunch(turnsOnAutomatically: turnsOnAutomatically,
                                                      lastSessionEndedUnexpectedly: lastSessionEndedUnexpectedly)

        forwarder?.stoppedHandler = { [weak self] _ in
            MainActor.assumeIsolated { self?.ended() }
        }
        forwarder?.touchPointsChangedHandler = { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let forwarder = self.forwarder else { return }
                self.touchesChanged?(forwarder.touchPoints.map(\.pointValue))
            }
        }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        })
        observers.append(center.addObserver(forName: NSApplication.willTerminateNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.shutDown() }
        })
        // `kill` and logging out must end the session as cleanly as Quit does: the panel goes
        // back to the system and the marker goes away.
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { MainActor.assumeIsolated { NSApplication.shared.terminate(nil) } }
            source.resume()
            signalSources.append(source)
        }
        // The app has to notice a touchscreen coming and going while its panel is closed, so
        // this runs for as long as the app does, not for as long as a view is on screen.
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refresh()
        stayAwake(wantsTouch || turnsOnAutomatically)
    }

    // MARK: - What the views show

    var conditions: TouchConditions {
        TouchConditions(wantsTouch: wantsTouch, isRunning: isRunning, hasAccess: hasAccess,
                        touchUpIsRunning: touchUpIsRunning,
                        hasPanelChoice: selectedPanelID != nil,
                        panelIsConnected: panelChoices.contains { $0.id == selectedPanelID && $0.isConnected },
                        hasDisplayChoice: selectedDisplayID != nil,
                        displayIsConnected: displayChoices.contains { $0.id == selectedDisplayID && $0.isConnected },
                        failure: failure)
    }

    var status: TouchStatus { TouchStatus(conditions) }

    var menuBarState: MenuBarState {
        TouchDecision.menuBarState(status, hasAccess: hasAccess && inputMonitoring != .denied, heldBack: heldBack)
    }

    /// The display the touchscreen belongs to, which is how the user thinks of it.
    var selectionName: String? {
        displayChoices.first { $0.id == selectedDisplayID }?.name
            ?? panelChoices.first { $0.id == selectedPanelID }?.name
    }

    var title: String { selectionName ?? "Virtual Touch" }

    var statusText: String {
        switch status {
        case .off: return String(localized: "Touch is off")
        case .on: return String(localized: "Touch is on")
        case .ready: return String(localized: "Turning on…")
        case .needsAccess: return String(localized: "Needs permission")
        case .touchUpIsRunning: return String(localized: "Touch Up is in the way")
        case .noTouchscreen: return String(localized: "No touchscreen connected")
        case .waitingForTouchscreen: return String(localized: "Waiting for the touchscreen")
        case .waitingForDisplay: return selectedDisplayID == nil ? String(localized: "No display chosen") : String(localized: "Waiting for the display")
        case .failed: return String(localized: "Couldn't turn on")
        }
    }

    var notice: Notice? {
        // A permission that is allowed while the app runs is not seen by it: the system gives
        // a process the answer it had at launch. So both notices say to reopen the app.
        if !hasAccess {
            return Notice(text: String(localized: "Allow Virtual Touch under Privacy & Security → \(PrivacyList.postEvent) so it can create the touchscreen, then quit and reopen Virtual Touch."),
                          action: .openPostEventSettings)
        }
        if inputMonitoring == .denied {
            return Notice(text: VTForwarder.inputMonitoringDeniedReason, action: .openInputMonitoringSettings)
        }
        if heldBack {
            return Notice(text: String(localized: "Touch was left off because Virtual Touch didn't shut down cleanly last time. Turn it on when you're ready."))
        }
        switch status {
        case .touchUpIsRunning:
            return Notice(text: String(localized: "Touch Up is using the touchscreen. Quit it to turn touch on."), action: .quitTouchUp)
        case .failed(let reason):
            return Notice(text: reason, isError: true,
                          action: reason == VTForwarder.inputMonitoringDeniedReason ? .openInputMonitoringSettings : nil)
        case .waitingForDisplay where selectedDisplayID == nil:
            return Notice(text: String(localized: "Choose the touchscreen's display in Settings."), action: .openSettings)
        default:
            return nil
        }
    }

    // MARK: - What the user does

    func setWantsTouch(_ on: Bool) {
        guard isLive else { return }
        failure = nil
        readySince = nil
        if on {
            if heldBack {               // turning it on by hand is the user's go-ahead
                heldBack = false
                marker.clear()
            }
            wantsTouch = true
            refresh()
            switch status {
            case .ready: start(userAsked: true)
            case .needsAccess: VTForwarder.requestPostEventAccess()     // the system's own request
            default: break              // the status line says what is missing; touch comes on when it arrives
            }
        } else {
            wantsTouch = false
            if isRunning {
                forwarder?.stop()
                ended()
            }
        }
    }

    func choosePanel(_ id: String?) {
        guard isLive, !isRunning, id != selectedPanelID else { return }
        selectedPanelID = id
        defaults.set(id, forKey: "panel")
        failure = nil
        refresh()
    }

    func chooseDisplay(_ id: String?) {
        guard isLive, !isRunning, id != selectedDisplayID else { return }
        selectedDisplayID = id
        defaults.set(id, forKey: "display")
        failure = nil
        refresh()
    }

    func setTurnsOnAutomatically(_ on: Bool) {
        guard isLive else { return }
        turnsOnAutomatically = on
        defaults.set(on, forKey: "turnsOnAutomatically")
    }

    func setOpensAtLogin(_ on: Bool) {
        guard isLive else { return }
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginItemNote = nil
        } catch {
            loginItemNote = error.localizedDescription
        }
        refreshLoginItem()
    }

    /// The system is the only record of this, so the switch always shows what the system says.
    /// Asked for only while the settings window is open: it is a question to another process.
    func refreshLoginItem() {
        guard isLive else { return }
        let status = SMAppService.mainApp.status
        set(\.opensAtLogin, status == .enabled)
        if status == .requiresApproval {
            set(\.loginItemNote, String(localized: "Allow Virtual Touch under System Settings → General → Login Items."))
        } else if status == .enabled {
            set(\.loginItemNote, nil)
        }
    }

    /// Opens the list that lets the app create the virtual touchscreen. The list's name has
    /// changed (see `PrivacyList`); its address has not.
    func openPostEventSettings() {
        guard isLive else { return }
        VTForwarder.requestPostEventAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func openInputMonitoringSettings() {
        guard isLive else { return }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    func quitTouchUp() {
        guard isLive else { return }
        NSRunningApplication.runningApplications(withBundleIdentifier: Self.touchUpBundleIdentifier)
            .forEach { $0.terminate() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.tick() }
    }

    // MARK: - Keeping up with the world

    /// Looks at what is connected and, when touch is wanted and nothing is missing any more,
    /// turns it on.
    func tick() {
        guard isLive else { return }
        refresh()
        stayAwake(wantsTouch || turnsOnAutomatically)
        let status = self.status
        guard status == .ready else { readySince = nil; return }
        let since = readySince ?? Date()
        readySince = since
        if TouchDecision.startsNow(status, readyFor: Date().timeIntervalSince(since), userAsked: false) {
            start(userAsked: false)
        }
    }

    func refresh() {
        guard isLive else { return }
        set(\.hasAccess, VTForwarder.hasPostEventAccess())
        set(\.inputMonitoring, VTForwarder.inputMonitoringConsent())
        set(\.touchUpIsRunning, !NSRunningApplication
            .runningApplications(withBundleIdentifier: Self.touchUpBundleIdentifier).isEmpty)
        if isRunning {
            set(\.forwardedCount, forwarder?.forwardedCount ?? 0)
            set(\.droppedCount, forwarder?.droppedCount ?? 0)
        }

        // Displays. An external one is the default; the built-in display is only ever the
        // user's own choice, because a touchscreen bound to it sends every touch to the wrong place.
        var external: String?
        var displays: [Choice] = NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
                  let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue(),
                  let string = CFUUIDCreateString(nil, uuid) as String? else { return nil }
            if external == nil, CGDisplayIsBuiltin(number) == 0 { external = string }
            return Choice(id: string, name: screen.localizedName)
        }
        if selectedDisplayID == nil, let external {
            selectedDisplayID = external
            defaults.set(external, forKey: "display")
        }
        if let chosen = selectedDisplayID {
            if let connected = displays.first(where: { $0.id == chosen }) {
                if connected.name != rememberedDisplayName {
                    rememberedDisplayName = connected.name
                    defaults.set(connected.name, forKey: "displayName")
                }
            } else {
                displays.append(Choice(id: chosen, name: rememberedDisplayName ?? String(localized: "Display"), isConnected: false))
            }
        }
        set(\.displayChoices, displays)

        // While forwarding, the touchscreen choice describes what is running; leave it alone.
        guard !isRunning else { return }
        panels = VTForwarder.connectedPanels()
        if selectedPanelID == nil, let first = panels.first {
            selectedPanelID = first.identifier
            defaults.set(first.identifier, forKey: "panel")
        } else if let chosen = selectedPanelID, selectedPanel == nil,
                  let moved = panels.first(where: { Self.model(of: $0.identifier) == Self.model(of: chosen) }) {
            // The same touchscreen on another USB port.
            selectedPanelID = moved.identifier
            defaults.set(moved.identifier, forKey: "panel")
        }
        var choices = panels.map { Choice(id: $0.identifier, name: $0.name) }
        if let chosen = selectedPanelID {
            if let connected = choices.first(where: { $0.id == chosen }) {
                if connected.name != rememberedPanelName {
                    rememberedPanelName = connected.name
                    defaults.set(connected.name, forKey: "panelName")
                }
            } else {
                choices.append(Choice(id: chosen, name: rememberedPanelName ?? String(localized: "Touchscreen"), isConnected: false))
            }
        }
        set(\.panelChoices, choices)

        let isConnected = selectedPanel != nil
        if panelWasConnected == false, isConnected {
            // The touchscreen came back: an earlier failure says nothing about it any more.
            set(\.failure, nil)
            if !wantsTouch, TouchDecision.switchesOnWhenTouchscreenArrives(turnsOnAutomatically: turnsOnAutomatically,
                                                                         heldBack: heldBack) {
                wantsTouch = true
            }
        }
        panelWasConnected = isConnected
    }

    // MARK: - Starting and stopping

    private var selectedPanel: VTPanel? {
        panels.first { $0.identifier == selectedPanelID }
    }

    /// "vendor:product" out of "vendor:product@location".
    private static func model(of identifier: String) -> Substring {
        identifier.prefix { $0 != "@" }
    }

    private func start(userAsked: Bool) {
        guard let forwarder, status == .ready, let panel = selectedPanel, let display = selectedDisplayID else { return }
        readySince = nil
        // The marker goes on disk first. Without it a start that takes the login session down
        // would be repeated at the next login, so the app never starts by itself without one.
        if !marker.write(), !userAsked {
            failure = String(localized: "Couldn't prepare to turn touch on. Turn it on by hand.")
            return
        }
        var reason: NSString?
        if forwarder.start(with: panel, displayUUID: display, reason: &reason) {
            failure = nil
            isRunning = true
            forwardedCount = 0
            droppedCount = 0
        } else {
            marker.clear()
            failure = (reason as String?) ?? String(localized: "Couldn't turn touch on.")
            set(\.hasAccess, VTForwarder.hasPostEventAccess())
            set(\.inputMonitoring, VTForwarder.inputMonitoringConsent())
        }
    }

    /// The virtual touchscreen is gone again, because the user turned touch off or because the
    /// touchscreen was unplugged. `wantsTouch` is left alone, so an unplugged one is waited for.
    private func ended() {
        set(\.forwardedCount, forwarder?.forwardedCount ?? 0)
        set(\.droppedCount, forwarder?.droppedCount ?? 0)
        isRunning = false
        readySince = nil
        marker.clear()
        refresh()
    }

    private func shutDown() {
        timer?.invalidate()
        guard isRunning else { return }
        forwarder?.stop()               // give the panel back before exiting
        isRunning = false
        marker.clear()
    }

    /// macOS slows the timers of an app that shows no window, and this app's panel is closed
    /// most of the time. While it has something to wait for or to keep going, it says so; an
    /// app whose touch is off and that starts nothing by itself is left to be slowed down.
    private func stayAwake(_ needed: Bool) {
        if needed, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                             reason: String(localized: "Watching for the touchscreen"))
        } else if !needed, let held = activity {
            ProcessInfo.processInfo.endActivity(held)
            activity = nil
        }
    }

    /// Assigns only real changes: every assignment redraws the menu bar icon and any open window.
    private func set<Value: Equatable>(_ keyPath: ReferenceWritableKeyPath<ForwardingModel, Value>, _ value: Value) {
        if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
    }

    // MARK: - Pictures

    /// A model that shows the given situation and touches nothing: no devices, no preferences,
    /// no login item. Used to draw the views for `--snapshot`.
    init(showing conditions: TouchConditions, heldBack: Bool = false, forwardedCount: Int = 0,
         turnsOnAutomatically: Bool = false, opensAtLogin: Bool = false, inputMonitoring: VTConsent = .allowed) {
        isLive = false
        forwarder = nil
        self.inputMonitoring = inputMonitoring
        wantsTouch = conditions.wantsTouch
        isRunning = conditions.isRunning
        hasAccess = conditions.hasAccess
        touchUpIsRunning = conditions.touchUpIsRunning
        failure = conditions.failure
        if conditions.hasPanelChoice {
            selectedPanelID = "panel"
            panelChoices = [Choice(id: "panel", name: "2770L pCAP HID", isConnected: conditions.panelIsConnected)]
        }
        displayChoices = [Choice(id: "built-in", name: "Built-in Retina Display")]
        if conditions.hasDisplayChoice {
            selectedDisplayID = "display"
            displayChoices.append(Choice(id: "display", name: "ELO ET2770L", isConnected: conditions.displayIsConnected))
        }
        self.heldBack = heldBack
        self.forwardedCount = forwardedCount
        self.turnsOnAutomatically = turnsOnAutomatically
        self.opensAtLogin = opensAtLogin
    }
}
