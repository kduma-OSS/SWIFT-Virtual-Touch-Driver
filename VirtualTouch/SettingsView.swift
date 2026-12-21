import SwiftUI

/// The things that are set once: which touchscreen, which display, and what the app does by
/// itself. It lies straight on the settings window's sheet of glass (see Windows.swift).
struct SettingsView: View {
    static let width: CGFloat = 480
    /// Room for the window's close, minimise and zoom buttons above the header. The window has
    /// no title bar, and the sheet runs to its top edge.
    static let topInset: CGFloat = 40
    static let repositoryURL = URL(string: "https://github.com/kduma-OSS/SWIFT-Virtual-Touch-Driver")!

    let model: ForwardingModel

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            header

            section("Touchscreen", footer: model.isRunning ? LocalizedStringKey("Turn touch off to change these.") : nil) {
                row("Touchscreen", symbol: "hand.point.up.left") {
                    Picker("Touchscreen", selection: Binding(get: { model.selectedPanelID },
                                                             set: { model.choosePanel($0) })) {
                        if model.selectedPanelID == nil {
                            Text("None connected").tag(String?.none)
                        }
                        ForEach(model.panelChoices) { Text(label(of: $0)).tag(Optional($0.id)) }
                    }
                    .labelsHidden().fixedSize()
                }
                Divider()
                row("Display", symbol: "display") {
                    Picker("Display", selection: Binding(get: { model.selectedDisplayID },
                                                         set: { model.chooseDisplay($0) })) {
                        if model.selectedDisplayID == nil {
                            Text("Choose a display").tag(String?.none)
                        }
                        ForEach(model.displayChoices) { Text(label(of: $0)).tag(Optional($0.id)) }
                    }
                    .labelsHidden().fixedSize()
                }
            }
            .disabled(model.isRunning)

            section("Startup", footer: LocalizedStringKey("Touch comes on when Virtual Touch opens and when the touchscreen is connected. After an unexpected shutdown it stays off until you turn it on."),
                    note: model.loginItemNote) {
                row("Open at login", symbol: "arrow.right.to.line") {
                    Toggle("Open at login", isOn: Binding(get: { model.opensAtLogin },
                                                          set: { model.setOpensAtLogin($0) }))
                        .toggleStyle(.switch).labelsHidden()
                }
                Divider()
                row("Turn touch on automatically", symbol: "bolt") {
                    Toggle("Turn touch on automatically", isOn: Binding(get: { model.turnsOnAutomatically },
                                                                        set: { model.setTurnsOnAutomatically($0) }))
                        .toggleStyle(.switch).labelsHidden()
                }
            }

            // The two rows are named after the lists in System Settings they stand for.
            section("Diagnostics", footer: model.hasAccess && model.inputMonitoring == .allowed ? nil
                        : LocalizedStringKey("Virtual Touch sees a permission only after it is quit and reopened.")) {
                row(verbatim: PrivacyList.postEvent, symbol: "lock.shield") {
                    if model.hasAccess {
                        Label("Allowed", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.secondary)
                    } else {
                        Button("Allow…") { model.openPostEventSettings() }
                            .buttonStyle(.glass)
                    }
                }
                Divider()
                row(verbatim: PrivacyList.inputMonitoring, symbol: "keyboard") {
                    if model.inputMonitoring == .allowed {
                        Label("Allowed", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.secondary)
                    } else {
                        Button("Allow…") { model.openInputMonitoringSettings() }
                            .buttonStyle(.glass)
                    }
                }
                Divider()
                row("Reports passed on", symbol: "arrow.left.arrow.right") {
                    Text(model.forwardedCount.formatted())
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                if model.droppedCount > 0 {
                    Divider()
                    row("Reports dropped", symbol: "exclamationmark.triangle") {
                        Text(model.droppedCount.formatted())
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Link(destination: Self.repositoryURL) {
                Label("View on GitHub", systemImage: "arrow.up.right")
            }
            .buttonStyle(.glass)
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 22)
        .padding(.top, Self.topInset)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        // Coming back from System Settings, where the login item or the permission was allowed.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshLoginItem()
            model.tick()
        }
    }

    /// The app, what it is doing, and the same switch as in the panel.
    private var header: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .frame(width: 60, height: 60)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Virtual Touch")
                    .font(.title2.weight(.semibold))
                HStack(spacing: 5) {
                    if model.menuBarState == .attention {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .accessibilityHidden(true)
                    }
                    Text(model.selectionName.map { "\($0) · \(model.statusText)" } ?? model.statusText)
                        .foregroundStyle(model.menuBarState == .attention ? .primary : .secondary)
                }
                .font(.callout)
            }
            Spacer(minLength: 12)
            TouchSwitch(model: model)
                .controlSize(.large)
        }
    }

    /// A titled pane with its rows, and a caption under it.
    private func section(_ title: LocalizedStringKey, footer: LocalizedStringKey? = nil, note: String? = nil,
                         @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
            VStack(spacing: 10) {
                rows()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .modifier(Pane(cornerRadius: 18))
            if let footer {
                Text(footer)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
            }
            if let note {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                    Text(note)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.footnote)
                .padding(.horizontal, 6)
            }
        }
    }

    private func row(_ title: LocalizedStringKey, symbol: String, @ViewBuilder control: () -> some View) -> some View {
        row(title: Text(title), symbol: symbol, control: control)
    }

    /// A row whose title is already localized, such as the name of a list in System Settings.
    private func row(verbatim title: String, symbol: String, @ViewBuilder control: () -> some View) -> some View {
        row(title: Text(verbatim: title), symbol: symbol, control: control)
    }

    private func row(title: Text, symbol: String, @ViewBuilder control: () -> some View) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
                .frame(width: 22)
                .accessibilityHidden(true)
            title
                .lineLimit(1)
                .fixedSize()
            Spacer(minLength: 12)
            control()
        }
        .frame(minHeight: 24)
    }

    private func label(of choice: Choice) -> String {
        choice.isConnected ? choice.name : String(localized: "\(choice.name) (not connected)")
    }
}
