import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// What the test row of a card shows: the user's test while the card is open, else the last call that failed.
enum ConnectionTestShown: Equatable {
    case none
    case test(ConnectionTestState)
    case lastCall(ConnectionCallRecord)

    /// The failure under the row, which its box tells in full.
    var failure: ConnectionFailure? {
        switch self {
        case .test(.failed(let failure)): failure
        case .lastCall(let record): record.failure
        case .none, .test: nil
        }
    }
}

extension SettingsModel {
    /// What the test row of `name` shows: a test of the user's comes first, a failed last call after it.
    func testShown(of name: String) -> ConnectionTestShown {
        let store = app.connections
        if let test = store.tests[name] { return .test(test) }
        if let record = store.failedCalls[name], record.failure != nil { return .lastCall(record) }
        return .none
    }
}

/// Sizes of the test row: as tall as a field, 8 above it as between the rows of fields, and 8 to the box under it.
enum ConnectionTestMetrics {
    static let rowHeight = DesignTokens.Size.control
    static let gap = DesignTokens.Space.s8
}

/// The test row under the fields a card tests: `Test connection` on the labels' left edge, and what the test found
/// beside it, a dot and a caption; a failure's box under it, unless SIGN-IN under the row tells it.
struct ConnectionTestRow: View {
    var model: SettingsModel
    var entry: ConnectionEntry
    @Environment(\.settingsFonts) private var fonts

    private var store: ConnectionsStore { model.app.connections }
    private var shown: ConnectionTestShown { model.testShown(of: entry.name) }

    var body: some View {
        let shown = shown
        VStack(alignment: .leading, spacing: ConnectionTestMetrics.gap) {
            HStack(spacing: ConnectionTestMetrics.gap) {
                link(shown)
                result(shown)
                Spacer(minLength: 0)
            }
            .frame(height: ConnectionTestMetrics.rowHeight)
            if let failure = shown.failure, !isToldBySignIn(failure) { details(failure, shown: shown) }
        }
        .padding(.top, ConnectionTestMetrics.gap)
        .padding(.horizontal, ConnectionsMetrics.sideInset)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Whether SIGN-IN right under the row says what to do, which a box would say again.
    private func isToldBySignIn(_ failure: ConnectionFailure) -> Bool {
        failure.cause == .needsSignIn && model.signIns.showsGroup(of: entry.name)
    }

    @ViewBuilder private func link(_ shown: ConnectionTestShown) -> some View {
        let title = shown == .none ? "Test connection" : "Test again"
        if shown == .test(.running) {
            Text(title).font(fonts.field).foregroundStyle(Theme.Color.textDisabled.color)
        } else {
            SettingsLink(title: title, font: fonts.field, hovers: true) { store.test(entry.name) }
                .accessibilityLabel(title)
        }
    }

    @ViewBuilder private func result(_ shown: ConnectionTestShown) -> some View {
        if let words = ConnectionsPage.testLine(shown, passed: \.words, now: .now) {
            HStack(spacing: DesignTokens.Space.s6) {
                switch shown {
                case .test(.running):
                    PulsingDot(color: Theme.Color.statusWorking.color, diameter: Metrics.dotLarge)
                case .test(.passed):
                    Circle().fill(Theme.Color.statusDone.color).frame(width: Metrics.dotLarge, height: Metrics.dotLarge)
                default:
                    Circle().fill(Theme.Color.statusError.color).frame(
                        width: Metrics.dotLarge,
                        height: Metrics.dotLarge
                    )
                }
                Text(words)
                    .font(fonts.font(DesignTokens.Text.caption))
                    .foregroundStyle((shown.failure == nil ? Theme.Color.textBody : Theme.Color.statusError).color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(words)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(words)
        }
    }

    private func details(_ failure: ConnectionFailure, shown: ConnectionTestShown) -> some View {
        var title = failure.detail
        var fix = failure.fix
        if case .lastCall(let record) = shown { (title, fix) = ConnectionsPage.lastCallBox(record) }
        return ConnectionTestBox(title: title, fix: fix, output: failure.output, hasAction: hasAction(failure)) {
            action(of: failure)
        }
    }

    private func hasAction(_ failure: ConnectionFailure) -> Bool {
        switch failure.cause {
        case .keyChanged, .notTrusted: true
        case .keyNotAccepted: ConnectionsPage.version(of: entry)?.secretNames.isEmpty == false
        default: false
        }
    }

    @ViewBuilder private func action(of failure: ConnectionFailure) -> some View {
        switch failure.cause {
        case .keyChanged:
            FlowBorderedButton {
                model.connectionsPage.dialog = .trust(connection: entry.name)
            } label: {
                Text("Trust the new key…").font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
            }
            .accessibilityLabel("Trust the new key…")
        case .notTrusted:
            // A test asks about the server's key, as the first one did.
            FlowBorderedButton {
                store.test(entry.name)
            } label: {
                Text("Trust this server…").font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
            }
            .accessibilityLabel("Trust this server…")
        case .keyNotAccepted:
            if let secret = ConnectionsPage.version(of: entry)?.secretNames.first {
                SettingsLink(title: "Change key…", font: fonts.field, hovers: true) {
                    model.connectionsPage.dialog = .secret(connection: entry.name, name: secret, isSet: false)
                }
            }
        default:
            EmptyView()
        }
    }
}

/// The red box under a test row: what happened, what to do, the server's last words, and the button that helps.
struct ConnectionTestBox<Action: View>: View {
    var title: String
    var fix: String
    var output: String
    /// Whether ``action`` holds a button: an empty one takes no line.
    var hasAction: Bool
    @ViewBuilder var action: Action
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s6) {
            Text(title)
                .font(fonts.field)
                .fontWeight(.medium)
                .foregroundStyle(Theme.Color.statusError.color)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if !fix.isEmpty {
                Text(fix)
                    .font(fonts.field)
                    .foregroundStyle(Theme.Color.textBody.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !output.isEmpty {
                Text(output)
                    .font(fonts.monoSmall)
                    .foregroundStyle(Theme.Color.textBody.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if hasAction {
                HStack(spacing: DesignTokens.Space.s12) { action }.padding(.top, DesignTokens.Space.s2)
            }
        }
        .padding(ConnectionsMetrics.reasonInsets)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.md).fill(Theme.Color.statusErrorFill.color))
        .overlay(RoundedRectangle(cornerRadius: DesignTokens.Radius.md).strokeBorder(Theme.Color.statusError.color))
    }
}
