import SwiftUI

struct VirtualTouchApp: App {
    @State private var model = ForwardingModel()

    var body: some Scene {
        MenuBarExtra {
            ControlPanel(model: model)
        } label: {
            Image(systemName: model.isRunning ? "hand.tap.fill" : "hand.tap")
                .accessibilityLabel("Virtual Touch")
        }
        .menuBarExtraStyle(.window)
    }
}

struct ControlPanel: View {
    @Bindable var model: ForwardingModel

    var body: some View {
        GlassEffectContainer(spacing: 12) {
            VStack(alignment: .leading, spacing: 12) {
                header
                selection
                notices
                startStopButton
                footer
            }
            .padding(16)
        }
        .frame(width: 340)
        .onAppear { model.refresh() }
        .task {
            // Keeps the lists and the permission state current while the panel is open.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                model.refresh()
            }
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Virtual Touch").font(.headline)
                Text("Native touch for an external touchscreen")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Label(model.isRunning ? "Active" : "Off", systemImage: model.isRunning ? "circle.fill" : "circle")
                .font(.caption.weight(.medium))
                .foregroundStyle(model.isRunning ? .green : .secondary)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .glassEffect(.regular, in: .capsule)
        }
    }

    private var selection: some View {
        VStack(spacing: 10) {
            row("Touchscreen") {
                if model.panels.isEmpty {
                    Text("None connected").foregroundStyle(.secondary)
                } else {
                    Picker("Touchscreen", selection: $model.selectedPanelID) {
                        ForEach(model.panels, id: \.identifier) { panel in
                            Text(panel.name).tag(Optional(panel.identifier))
                        }
                    }
                    .labelsHidden().fixedSize()
                }
            }
            Divider()
            row("Display") {
                Picker("Display", selection: $model.selectedDisplayID) {
                    ForEach(model.displays) { display in
                        Text(display.name).tag(Optional(display.id))
                    }
                }
                .labelsHidden().fixedSize()
            }
        }
        .disabled(model.isRunning)
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 14))
    }

    /// A form row with the label at the leading edge and the control at the trailing edge.
    private func row(_ label: String, @ViewBuilder control: () -> some View) -> some View {
        HStack {
            Text(label)
            Spacer(minLength: 12)
            control()
        }
    }

    @ViewBuilder private var notices: some View {
        if !model.hasAccess {
            notice(symbol: "lock.shield", tint: .orange,
                   text: "Allow Virtual Touch under Privacy & Security → Accessibility so it can create the touchscreen.",
                   action: "Open Settings…") { model.requestAccess() }
        }
        if model.touchUpIsRunning && !model.isRunning {
            notice(symbol: "exclamationmark.triangle", tint: .orange,
                   text: "Touch Up is using the touchscreen. Quit it before starting.",
                   action: "Quit Touch Up") { model.quitTouchUp() }
        }
        if let message = model.message {
            notice(symbol: "xmark.octagon", tint: .red, text: message, action: nil) {}
        }
    }

    private func notice(symbol: String, tint: Color, text: String, action: String?,
                        perform: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 6) {
                Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
                if let action {
                    Button(action, action: perform).buttonStyle(.glass).controlSize(.small)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .glassEffect(.regular.tint(tint.opacity(0.18)), in: .rect(cornerRadius: 14))
    }

    @ViewBuilder private var startStopButton: some View {
        if model.isRunning {
            Button { model.stop() } label: {
                Label("Stop", systemImage: "stop.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass).controlSize(.large)
        } else {
            Button { model.start() } label: {
                Label("Start", systemImage: "hand.tap.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent).controlSize(.large)
            .disabled(!model.canStart)
        }
    }

    private var footer: some View {
        HStack {
            Group {
                if model.isRunning || model.forwardedCount > 0 {
                    Text("\(model.forwardedCount) reports passed on"
                         + (model.droppedCount > 0 ? ", \(model.droppedCount) dropped" : ""))
                        .monospacedDigit()
                } else {
                    Text("Experimental. Save your work before the first start.")
                }
            }
            .font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("Quit") { NSApplication.shared.terminate(nil) }
                .buttonStyle(.glass).controlSize(.small)
                .keyboardShortcut("q")
        }
    }
}
