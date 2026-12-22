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
        if let test = store.testing.states[name] { return .test(test) }
        if let record = store.callLog.failed[name], record.failure != nil { return .lastCall(record) }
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
            SettingsLink(title: title, font: fonts.field, hovers: true) { store.testing.test(entry.name) }
                .accessibilityLabel(title)
        }
    }

    @ViewBuilder private func result(_ shown: ConnectionTestShown) -> some View {
        if let words = ConnectionsPage.testLine(shown, passed: \.words, now: .now) {
            HStack(spacing: DesignTokens.Space.s6) {
                switch shown {
                case .test(.running): StatusDot(style: .working, size: Metrics.dotMedium, pulses: true)
                case .test(.passed): StatusDot(style: .done, size: Metrics.dotMedium)
                default: StatusDot(style: .error, size: Metrics.dotMedium)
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
        return ConnectionTestBox(title: title, fix: fix, output: failure.output, actionKind: actionKind(of: failure)) {
            action(of: failure)
        }
    }

    private func actionKind(of failure: ConnectionFailure) -> ProblemActionKind? {
        switch failure.cause {
        case .keyChanged, .notTrusted: .button
        case .keyNotAccepted: ConnectionsPage.version(of: entry)?.secretNames.isEmpty == false ? .link : nil
        default: nil
        }
    }

    @ViewBuilder private func action(of failure: ConnectionFailure) -> some View {
        switch failure.cause {
        case .keyChanged:
            KitButton(title: "Trust the new key…") { model.connectionsPage.dialog = .trust(connection: entry.name) }
        case .notTrusted:
            // A test asks about the server's key, as the first one did.
            KitButton(title: "Trust this server…") { store.testing.test(entry.name) }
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

/// What failed under a test row, what to do, and the button that helps.
///
/// The red box, or ``ProblemOutput`` when the server printed something.
struct ConnectionTestBox<Action: View>: View {
    var title: String
    var fix: String
    var output: String
    /// What ``action`` holds; `nil` when it is empty, which takes no line.
    var actionKind: ProblemActionKind?
    @ViewBuilder var action: Action

    var body: some View {
        if output.isEmpty {
            if let actionKind {
                ProblemBox(reason: title, detail: fix.isEmpty ? nil : fix, actionKind: actionKind) { action }
            } else {
                ProblemBox(reason: title, detail: fix.isEmpty ? nil : fix)
            }
        } else if actionKind != nil {
            ProblemOutput(reason: title, fix: fix, output: output, program: "the server") { action }
        } else {
            ProblemOutput(reason: title, fix: fix, output: output, program: "the server") { EmptyView() }
        }
    }
}
