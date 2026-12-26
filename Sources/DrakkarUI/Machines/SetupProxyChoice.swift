import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// Use This Mac's proxy on Requirements, over a divider: the box, a loopback's warning, and Another proxy for this
/// server with the server's own fields.
struct SetupProxyChoice: View {
    var proxy: SetupProxy
    /// The note under the box; `nil` tells what goes through the proxy.
    var note: String?
    var isDivided = true

    var body: some View {
        if isDivided { Theme.Color.borderDivider.color.frame(height: 1) }
        VStack(alignment: .leading, spacing: DesignTokens.Space.s8) {
            if proxy.offersChoice {
                CheckLine(title: "Use This Mac’s proxy", note: note ?? proxy.note, isOn: proxy.usesMac) {
                    proxy.toggleUseMac()
                }
            }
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
                SettingsIcon(.chevronRight)
                    .icon(size: SetupProxyMetrics.chevron, color: color)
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
