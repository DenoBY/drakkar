import DrakkarCore
import DrakkarModel
import DrakkarState
import Observation
import SwiftUI

/// The server's proxy in its setup: Use This Mac's proxy, the server's own fields under Another proxy for this
/// server, and Change… of an install whose download of Claude Code failed.
///
/// Every choice goes straight to the proxy's settings, as in Settings › Proxy: the setup gives the server its proxy
/// before installing, and installs again when a failed download's proxy changes.
@Observable
@MainActor
package final class SetupProxy {
    /// The server set up.
    package let server: String
    /// The server's own fields.
    package let editor: ProxyEditor
    /// Whether the server's own fields are open.
    package private(set) var isOpen = false
    @ObservationIgnored private let source: any AgentProxyEditing
    /// The mode before Another proxy for this server opened the fields, back when they close.
    @ObservationIgnored private var before: ServerProxyMode?

    /// - Parameters:
    ///   - source: The proxy's settings.
    ///   - server: The server set up.
    ///   - isNew: A setup from its first step: a proxy of This Mac on its loopback is not the server's to begin with.
    package init(source: any AgentProxyEditing, server: String, isNew: Bool) {
        self.source = source
        self.server = server
        editor = ProxyEditor(machine: .server(server), source: source)
        editor.onCommit = { [weak self] in self?.typed() }
        if isNew, mode == .same, source.sameAsMac.proxy?.isLoopback == true { source.setServerMode(server, .none) }
    }

    /// The server's mode.
    package var mode: ServerProxyMode { source.setting(ofServer: server).mode }

    /// What Use This Mac's proxy gives: This Mac's Custom, else the proxy of its Claude Code settings.
    package var same: ResolvedAgentProxy { source.sameAsMac }

    /// Whether Requirements offers the choice: This Mac has a proxy.
    package var offersChoice: Bool { same.proxy != nil }

    /// Whether Use This Mac's proxy is ticked.
    package var usesMac: Bool { mode == .same }

    /// Ticks or unticks Use This Mac's proxy: ticked, the server's own fields close.
    package func toggleUseMac() {
        editor.commit()
        if usesMac {
            source.setServerMode(server, .none)
        } else {
            isOpen = false
            before = nil
            source.setServerMode(server, .same)
        }
    }

    /// Another proxy for this server: open, the server takes its own proxy and the box goes off; closed, the box is
    /// as it was.
    package func toggleFields() {
        if isOpen {
            editor.commit()
            isOpen = false
            source.setServerMode(server, before ?? .same)
            before = nil
        } else {
            before = mode
            isOpen = true
            source.setServerMode(server, .custom)
        }
    }

    /// Change… of a failed install: the server's own fields, its mode as it is until an address is saved.
    package func toggleFieldsAtInstall() {
        editor.commit()
        isOpen.toggle()
    }

    /// The fields were saved: an address that can be used makes the server's own proxy the one, as on Install.
    private func typed() {
        guard isOpen, mode != .custom, editor.value.problem == nil else { return }
        source.setServerMode(server, .custom)
    }

    /// The note under Use This Mac's proxy: the address, password as dots, where it comes from and what goes through
    /// it.
    package var note: String {
        guard let proxy = same.proxy else { return "" }
        let product = AgentKind.serverAgent.productName
        let from = same.source == .agentSettings ? " · from \(product) settings" : ""
        return "`\(proxy.shownAddress)`\(from) · downloading \(product) and the sign-in go through it"
    }

    /// The warning when This Mac's proxy listens on its loopback; `nil` for another.
    package var loopbackWarning: (title: String, text: String)? {
        guard let proxy = same.proxy, proxy.isLoopback else { return nil }
        return (
            "\(proxy.parts?.host ?? proxy.endpoint) on the server is the server itself",
            "This Mac’s proxy listens on this Mac, so downloads on \(server) can’t reach it. Give \(server) a proxy it "
                + "reaches, or none."
        )
    }

    /// The line of a failed install: what its downloads went through, before Change….
    package var installLine: String {
        let resolved = source.resolved(ofServer: server)
        guard let proxy = resolved.proxy else { return "Downloads go without a proxy" }
        let url = proxy.shownAddress
        return resolved.source == .serverCustom
            ? "Downloads go through the proxy `\(url)`" : "Downloads go through This Mac’s proxy `\(url)`"
    }

    /// Why Check is grey: an address that can't be used, or a server whose Drakkar does not answer yet.
    package var checkBlocker: String? {
        if let problem = editor.value.problem { return problem.words }
        if source.checkState(of: editor.machine) == .waitsForConnection {
            return "Drakkar checks it from \(server) once it’s installed there."
        }
        return nil
    }

    /// The status line of the check from the server.
    package var status: ProxyStatus? {
        let state = source.checkState(of: editor.machine)
        guard state != .waitsForConnection else { return nil }
        return ProxyWords.status(state, server: server)
    }
}

/// Use This Mac's proxy on Requirements, over a divider: the box, a loopback's warning, and Another proxy for this
/// server with the server's own fields.
struct SetupProxyChoice: View {
    var proxy: SetupProxy

    var body: some View {
        Theme.Color.borderDivider.color.frame(height: 1)
        VStack(alignment: .leading, spacing: DesignTokens.Space.s8) {
            CheckLine(title: "Use This Mac’s proxy", note: proxy.note, isOn: proxy.usesMac) { proxy.toggleUseMac() }
            Group {
                if let warning = proxy.loopbackWarning {
                    ProxyWarning(title: warning.title, text: warning.text, width: SetupProxyMetrics.warningWidth)
                }
                SetupProxyToggle(title: "Another proxy for this server", isOpen: proxy.isOpen) { proxy.toggleFields() }
            }
            .padding(.leading, ProxySettingsMetrics.wizardIndent)
            if proxy.isOpen { SetupProxyFields(proxy: proxy, afterInstall: false) }
        }
    }
}

/// The line of an install whose download failed: what it went through and Change…, which opens the server's own
/// fields here.
struct SetupProxyInstallLine: View {
    var proxy: SetupProxy
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s8) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                MachineText.rich(proxy.installLine, fonts: fonts, mono: fonts.monoSmall)
                    .foregroundStyle(Theme.Color.textBody.color)
                Text(" · ").font(fonts.field).foregroundStyle(Theme.Color.textMuted.color)
                SetupProxyToggle(title: "Change…", isOpen: proxy.isOpen) { proxy.toggleFieldsAtInstall() }
            }
            if proxy.isOpen {
                SetupProxyFields(proxy: proxy, afterInstall: true)
                    .padding(.leading, -ProxySettingsMetrics.wizardIndent)
            }
        }
        .padding(.leading, MachineMetrics.icon + DesignTokens.Space.s10)
    }
}

/// Sizes of the proxy in the setup: the loopback's warning up to 520 wide.
enum SetupProxyMetrics {
    static let warningWidth = Scale.length(520)
    static let chevron: CGFloat = 10
}

/// A link that opens what is under it, its chevron turned down while open.
private struct SetupProxyToggle: View {
    var title: String
    var isOpen: Bool
    var toggle: () -> Void
    @Environment(\.settingsFonts) private var fonts
    @State private var hovering = false

    var body: some View {
        let color = (hovering ? Theme.Color.accentTextHover : Theme.Color.accentText).color
        Button(action: toggle) {
            HStack(spacing: DesignTokens.Space.s4) {
                Text(title).font(fonts.field).foregroundStyle(color)
                SettingsIcon(data: Icon.chevronRight.pathData)
                    .icon(size: SetupProxyMetrics.chevron, color: color, lineWidth: Icon.chevronRight.strokeWidth)
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
            }
        }
        .settingsButtonStyle()
        .onHover { hovering = $0 }
        .accessibilityLabel(title)
        .accessibilityValue(isOpen ? "open" : "closed")
    }
}

/// The server's own fields in the setup's grid, Check from the server under them.
private struct SetupProxyFields: View {
    var proxy: SetupProxy
    /// On Install after a failed download: the install goes again once a field is left.
    var afterInstall: Bool
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s8) {
            ProxyFields(editor: proxy.editor, server: proxy.server, layout: .wizard)
            ProxyWizardRow(label: "") {
                ProxyCheckRow(blocker: proxy.checkBlocker, says: nil, status: proxy.status) { proxy.editor.check() }
            }
            if afterInstall {
                ProxyWizardRow(label: "") {
                    Text("Install runs again with this proxy once you leave the field.")
                        .font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
                }
            }
        }
        .padding(.leading, ProxySettingsMetrics.wizardIndent)
    }
}
