import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// The environment of a connection as Settings › Connections shows and picks it.
enum ConnectionEnvironmentWords {
    /// The field's words: the environment, or `None`.
    static func label(of environment: ServerEnvironment?) -> String {
        environment?.rawValue ?? "None"
    }

    /// The menu of the field: `None`, a divider, then the environments from the safest to the most dangerous, a ✓ on
    /// the one chosen; it opens with no row lit.
    ///
    /// - Parameters:
    ///   - current: The environment chosen, `nil` for none.
    ///   - pick: Runs with the one picked.
    /// - Returns: The entries.
    static func menu(current: ServerEnvironment?, pick: @escaping (ServerEnvironment?) -> Void) -> [MenuEntry] {
        var none = MenuItem("None") { pick(nil) }
        none.tick = current == nil
        let environments = ServerEnvironment.allCases.map { environment in
            var item = MenuItem(environment.rawValue) { pick(environment) }
            item.tick = current == environment
            return MenuEntry.item(item)
        }
        return [.item(none), .divider] + environments
    }

    /// The width of the field and its menu.
    static let fieldWidth = Scale.length(180)
    static let menuWidth = Scale.length(200)
}

/// The Environment field of a card: the app's dropdown, its menu with a ✓ on the environment chosen.
struct ConnectionEnvironmentField: View {
    var environment: ServerEnvironment?
    var isEnabled: Bool
    var pick: (ServerEnvironment?) -> Void
    @State private var isOpen = false

    var body: some View {
        let label = ConnectionEnvironmentWords.label(of: environment)
        SettingsSelect(
            options: [SettingsOption(id: label, label: label)],
            selected: label,
            width: ConnectionEnvironmentWords.fieldWidth,
            compact: true,
            monoLabels: environment != nil,
            isEnabled: isEnabled,
            mutesLabel: environment == nil,
            isOpen: $isOpen,
            opensMenu: open(under:),
            pick: { _ in }
        )
        .accessibilityLabel("Environment")
        .accessibilityValue(label)
    }

    private func open(under view: NSView?) {
        guard let view, let window = view.window else { return }
        let entries = ConnectionEnvironmentWords.menu(current: environment, pick: pick)
        let menu = PopupMenu(entries, width: ConnectionEnvironmentWords.menuWidth)
        isOpen = true
        menu.show(in: window, anchor: view.convert(view.bounds, to: nil), placement: .belowLeading) {
            isOpen = false
        }
    }
}

/// The Environment field of a card, which changes the connection at once, as its other fields do.
struct ConnectionEnvironmentRow: View {
    var model: SettingsModel
    var entry: ConnectionEntry

    var body: some View {
        HStack(spacing: 0) {
            ConnectionEnvironmentField(
                environment: entry.current?.environment,
                // What waits for Allow is read-only here, as the fields are.
                isEnabled: entry.change == nil
            ) { picked in
                let store = model.app.connections
                let state = model.connectionsPage
                let name = entry.name
                Task {
                    do throws(AutomationActionError) {
                        try await store.setEnvironment(picked, of: name)
                        state.changeProblems[name] = nil
                    } catch {
                        state.changeProblems[name] = error.description
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }
}

/// The environment's tag at the end of a row's first line, in the style of Backlog's labels: mono 11, a
/// `border-control` frame, no fill; `production` in `accent-text`, the others muted.
struct ConnectionEnvironmentTag: View {
    var environment: ServerEnvironment
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        Text(environment.rawValue)
            .font(fonts.monoSmall)
            .foregroundStyle(
                (environment == .production ? Theme.Color.accentText : Theme.Color.textMuted).color
            )
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, ConnectionEnvironmentTagMetrics.padding)
            .frame(height: ConnectionEnvironmentTagMetrics.height)
            .overlay(
                RoundedRectangle(cornerRadius: ConnectionEnvironmentTagMetrics.radius)
                    .strokeBorder(Theme.Color.borderControl.color)
            )
            .accessibilityLabel(environment.rawValue)
    }
}

/// The tag's sizes: 16 tall, Backlog's chip's padding and corners.
enum ConnectionEnvironmentTagMetrics {
    static let height = Scale.length(16)
    static let padding = BacklogMetrics.chipPadding
    static let radius = CGFloat(DesignTokens.Radius.xs)
    /// The least room between the name and the tag.
    static let gap = DesignTokens.Space.s8
}
