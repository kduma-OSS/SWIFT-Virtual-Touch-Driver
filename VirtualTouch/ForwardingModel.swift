import AppKit
import Observation

struct DisplayChoice: Identifiable, Hashable {
    let id: String          // the display's UUID, which is what macOS matches the touchscreen against
    let name: String
    let isBuiltIn: Bool
}

@MainActor
@Observable
final class ForwardingModel {
    static let touchUpBundleIdentifier = "de.schafe.Touch-Up"

    private(set) var panels: [VTPanel] = []
    private(set) var displays: [DisplayChoice] = []
    var selectedPanelID: String? { didSet { UserDefaults.standard.set(selectedPanelID, forKey: "panel") } }
    var selectedDisplayID: String? { didSet { UserDefaults.standard.set(selectedDisplayID, forKey: "display") } }

    private(set) var isRunning = false
    private(set) var forwardedCount = 0
    private(set) var droppedCount = 0
    private(set) var message: String?
    private(set) var hasAccess = false
    private(set) var touchUpIsRunning = false

    private let forwarder = VTForwarder()
    private var statsTimer: Timer?
    private var observers: [NSObjectProtocol] = []

    init() {
        selectedPanelID = UserDefaults.standard.string(forKey: "panel")
        selectedDisplayID = UserDefaults.standard.string(forKey: "display")

        forwarder.stoppedHandler = { [weak self] reason in
            MainActor.assumeIsolated { self?.forwardingStopped(reason: reason) }
        }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        })
        observers.append(center.addObserver(forName: NSApplication.willTerminateNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }     // give the panel back before exiting
        })
        refresh()
    }

    var canStart: Bool {
        !isRunning && selectedPanel != nil && selectedDisplayID != nil && !touchUpIsRunning
    }

    private var selectedPanel: VTPanel? {
        panels.first { $0.identifier == selectedPanelID }
    }

    func refresh() {
        hasAccess = VTForwarder.hasPostEventAccess()
        touchUpIsRunning = !NSRunningApplication
            .runningApplications(withBundleIdentifier: Self.touchUpBundleIdentifier).isEmpty

        displays = NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
                  let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue(),
                  let string = CFUUIDCreateString(nil, uuid) as String? else { return nil }
            return DisplayChoice(id: string, name: screen.localizedName, isBuiltIn: CGDisplayIsBuiltin(number) != 0)
        }
        // While forwarding, the selection describes what is running; leave it alone.
        guard !isRunning else { return }
        panels = VTForwarder.connectedPanels()
        if !panels.contains(where: { $0.identifier == selectedPanelID }) {
            selectedPanelID = panels.first?.identifier
        }
        if !displays.contains(where: { $0.id == selectedDisplayID }) {
            selectedDisplayID = (displays.first { !$0.isBuiltIn } ?? displays.first)?.id
        }
    }

    func start() {
        refresh()
        guard canStart, let panel = selectedPanel, let display = selectedDisplayID else { return }
        var reason: NSString?
        if forwarder.start(with: panel, displayUUID: display, reason: &reason) {
            message = nil
            isRunning = true
            forwardedCount = 0
            droppedCount = 0
            let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateCounters() }
            }
            RunLoop.main.add(timer, forMode: .common)      // keeps counting while a menu is open
            statsTimer = timer
        } else {
            message = (reason as String?) ?? "Could not start."
            if !VTForwarder.hasPostEventAccess() { VTForwarder.requestPostEventAccess() }
            hasAccess = VTForwarder.hasPostEventAccess()
        }
    }

    func stop() {
        guard isRunning else { return }
        forwarder.stop()
        forwardingStopped(reason: nil)
    }

    func requestAccess() {
        VTForwarder.requestPostEventAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func quitTouchUp() {
        NSRunningApplication.runningApplications(withBundleIdentifier: Self.touchUpBundleIdentifier)
            .forEach { $0.terminate() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.refresh() }
    }

    private func updateCounters() {
        forwardedCount = forwarder.forwardedCount
        droppedCount = forwarder.droppedCount
    }

    private func forwardingStopped(reason: String?) {
        updateCounters()
        statsTimer?.invalidate()
        statsTimer = nil
        isRunning = false
        message = reason
        refresh()
    }
}
