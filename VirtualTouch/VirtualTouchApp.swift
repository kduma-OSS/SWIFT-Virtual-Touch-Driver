import SwiftUI

/// The panel under the menu bar icon: what the touchscreen is doing and one switch.
/// Everything that is set once lives in the settings window.
/// It lies straight on the panel's sheet of glass (see Windows.swift).
struct ControlPanel: View {
    static let width: CGFloat = 340

    let model: ForwardingModel
    let showSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 11) {
                StatusBadge(state: model.menuBarState)
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.title)
                        .font(.headline)
                        .lineLimit(1)
                    // Trouble is said by the orange badge and in full-strength text. Thin coloured
                    // text is the first thing to get lost on clear glass.
                    Text(model.statusText)
                        .font(.subheadline)
                        .foregroundStyle(model.menuBarState == .attention ? .primary : .secondary)
                }
                Spacer(minLength: 8)
                TouchSwitch(model: model)
            }
            .padding(.horizontal, 4)

            if let notice = model.notice {
                NoticeView(notice: notice) { perform($0) }
            }

            HStack {
                Button { showSettings() } label: { Label("Settings…", systemImage: "gearshape") }
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }
                    .keyboardShortcut("q")
            }
            .buttonStyle(.glass)
        }
        .padding(14)
        .frame(width: Self.width)
    }

    private func perform(_ action: Notice.Action) {
        switch action {
        case .openPostEventSettings: model.openPostEventSettings()
        case .openInputMonitoringSettings: model.openInputMonitoringSettings()
        case .quitTouchUp: model.quitTouchUp()
        case .openSettings: showSettings()
        }
    }
}

/// A group of things on a sheet of glass. Glass cannot lie on glass, so a group is a faint pane:
/// a little lighter than the sheet, or tinted for a warning.
struct Pane: ViewModifier {
    var tint: Color?
    var cornerRadius: CGFloat = 16
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(fill, in: shape)
            .overlay(shape.strokeBorder(edge, lineWidth: 0.5))
    }

    private var fill: Color {
        if let tint { return tint.opacity(scheme == .dark ? 0.22 : 0.18) }
        return .white.opacity(scheme == .dark ? 0.07 : 0.24)
    }

    private var edge: Color {
        (tint ?? .white).opacity(scheme == .dark ? 0.14 : 0.38)
    }
}

/// The switch that turns touch on and off. It shows what the user asked for.
struct TouchSwitch: View {
    let model: ForwardingModel

    var body: some View {
        Toggle("Touch", isOn: Binding(get: { model.wantsTouch }, set: { model.setWantsTouch($0) }))
            .toggleStyle(.switch)
            .labelsHidden()
            .tint(.green)
    }
}

/// The status picture in a circle that is filled while touch is on or needs attention, the way
/// an active control is in Control Center.
struct StatusBadge: View {
    let state: MenuBarState
    var diameter: CGFloat = 36

    var body: some View {
        Image(nsImage: StatusGlyph.image(state))
            .renderingMode(.template)
            .foregroundStyle(state == .off ? AnyShapeStyle(.secondary) : AnyShapeStyle(.white))
            .frame(width: diameter, height: diameter)
            .background(fill, in: .circle)
            .accessibilityHidden(true)
    }

    private var fill: AnyShapeStyle {
        switch state {
        case .on: return AnyShapeStyle(Color.green.gradient)
        case .attention: return AnyShapeStyle(Color.orange.gradient)
        case .off: return AnyShapeStyle(.quaternary)
        }
    }
}

struct NoticeView: View {
    let notice: Notice
    let perform: (Notice.Action) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: notice.isError ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 8) {
                Text(notice.text)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                if let action = notice.action {
                    Button(title(of: action)) { perform(action) }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .modifier(Pane(tint: tint))
    }

    private var tint: Color { notice.isError ? .red : .orange }

    private func title(of action: Notice.Action) -> LocalizedStringKey {
        switch action {
        case .openPostEventSettings, .openInputMonitoringSettings: return LocalizedStringKey("Open System Settings…")
        case .quitTouchUp: return LocalizedStringKey("Quit Touch Up")
        case .openSettings: return LocalizedStringKey("Open Settings…")
        }
    }
}
