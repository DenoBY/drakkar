import DrakkarCore
import DrakkarModel
import DrakkarState
import Observation
import SwiftUI

/// The sign-ins of connections to their MCP servers as Settings › Connections shows and changes them: a row for
/// This Mac and each server that syncs connections.
///
/// ``ConnectionSignInsStore`` is the app's; the harness hands one of its own.
@MainActor
package protocol ConnectionSignInsEditing: AnyObject {
    func showsGroup(of name: String) -> Bool
    func rows(of name: String) -> [ConnectionSignInRow]
    func needsSignIn(_ name: String) -> Bool
    func isSignedInAnywhere(_ name: String) -> Bool
    func signIn(_ connection: String, on machine: SignInMachine)
    func cancelSignIn(_ connection: String, on machine: SignInMachine)
    func signOut(_ connection: String, on machine: SignInMachine) async
    func refresh() async
}

extension ConnectionSignInsStore: ConnectionSignInsEditing {}

extension SettingsModel {
    /// The sign-ins the page shows: the harness's when it handed one, else the app's.
    var signIns: any ConnectionSignInsEditing {
        connectionSignIns ?? app.connections.signIns
    }
}

/// SIGN-IN of a card: the caps label with `Each machine signs in on its own.`, then a row per machine, each with the
/// box of its last failure under it.
struct ConnectionSignInGroup: View {
    var model: SettingsModel
    var connection: String
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        ConnectionSectionLabel(title: "Sign-in") {
            Text(ConnectionsPage.signInNote)
                .font(fonts.font(DesignTokens.Text.caption, size: ConnectionsMetrics.hintSize))
                .foregroundStyle(Theme.Color.textMuted.color)
        }
        ForEach(model.signIns.rows(of: connection), id: \.machine) { row in
            ConnectionSignInRowView(model: model, connection: connection, row: row)
            if let failure = row.failure {
                ConnectionSignInFailureBox(failure: failure)
                    .padding(.horizontal, ConnectionsMetrics.sideInset)
                    .padding(.bottom, ConnectionsMetrics.signInBoxBottom)
            }
        }
    }
}

/// A machine's row: its name in the label column, what it stands at, where it keeps a sign-in, its link at the end.
private struct ConnectionSignInRowView: View {
    var model: SettingsModel
    var connection: String
    var row: ConnectionSignInRow
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        ConnectionRowBox {
            Text(row.machine.name)
                .font(fonts.field)
                .foregroundStyle((row.state == .offline ? Theme.Color.textFaint : Theme.Color.textMuted).color)
                .lineLimit(1)
                .frame(width: ConnectionsMetrics.propsLabelWidth, alignment: .leading)
                .padding(.trailing, ConnectionsMetrics.signInNameGap)
            words
            if case .signedIn = row.state {
                Text(ConnectionsPage.signInPlace(row.machine))
                    .font(fonts.font(DesignTokens.Text.caption, size: ConnectionsMetrics.hintSize))
                    .foregroundStyle(Theme.Color.textMuted.color)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if let action = row.action { link(action) }
        }
    }

    @ViewBuilder private var words: some View {
        let text = ConnectionsPage.signInWords(row.state)
        switch row.state {
        case .notSignedIn, .expired:
            Text(text).font(fonts.small).foregroundStyle(Theme.Color.statusError.color).lineLimit(1)
        case .signedIn:
            Text(text).font(fonts.field).foregroundStyle(Theme.Color.textBody.color).lineLimit(1)
        case .waiting, .offline:
            Text(text).font(fonts.field).foregroundStyle(Theme.Color.textMuted.color).lineLimit(1)
        }
    }

    @ViewBuilder private func link(_ action: ConnectionSignInAction) -> some View {
        let title = ConnectionsPage.signInLink(action)
        if row.isActionEnabled {
            SettingsLink(title: title, font: fonts.field, hovers: true) { run(action) }
                .accessibilityLabel("\(title) \(row.machine.name)")
        } else {
            Text(title)
                .font(fonts.field)
                .foregroundStyle(Theme.Color.textDisabled.color)
                .accessibilityLabel("\(title) \(row.machine.name)")
        }
    }

    private func run(_ action: ConnectionSignInAction) {
        let signIns = model.signIns
        switch action {
        case .signIn: signIns.signIn(connection, on: row.machine)
        case .cancel: signIns.cancelSignIn(connection, on: row.machine)
        case .signOut: Task { [connection, machine = row.machine] in await signIns.signOut(connection, on: machine) }
        }
    }
}

/// The red box under a machine's row: why its sign-in failed and what to do, `${NAME}` in the monospaced font.
private struct ConnectionSignInFailureBox: View {
    var failure: ConnectionSignInFailure
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s6) {
            Text(failure.why)
                .font(fonts.field)
                .fontWeight(.medium)
                .foregroundStyle(Theme.Color.statusError.color)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if !failure.fix.isEmpty {
                Text(fix).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(ConnectionsMetrics.reasonInsets)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.md).fill(Theme.Color.statusErrorFill.color))
        .overlay(RoundedRectangle(cornerRadius: DesignTokens.Radius.md).strokeBorder(Theme.Color.statusError.color))
    }

    private var fix: AttributedString {
        let code = fonts.font(DesignTokens.Text.monoSmall, size: ConnectionsMetrics.hintSize)
        var result = AttributedString()
        for part in ConnectionsPage.codeParts(of: failure.fix) {
            // A word joiner after `$`: a line may break before `{`, which would cut the name in two.
            let text = part.isCode ? part.text.replacing("${", with: "$\u{2060}{") : part.text
            var run = AttributedString(text)
            run.font = part.isCode ? code : fonts.field
            run.foregroundColor = (part.isCode ? Theme.Color.textPrimary : Theme.Color.textBody).color
            result.append(run)
        }
        return result
    }
}
