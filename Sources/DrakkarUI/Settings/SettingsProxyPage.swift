import DrakkarCore
import DrakkarModel
import DrakkarState
import Observation
import SwiftUI

/// What Settings › Proxy shows: the machine picked, the fields typed on each, the note of the imported proxy.
@Observable
@MainActor
package final class ProxyPageState {
    /// The server picked, `nil` for This Mac.
    package var selected: String?
    /// Whether This Mac's panel says its proxy came from `~/.claude/settings.json`: this opening of the page only, until
    /// This Mac's proxy changes.
    package private(set) var showsImport = false
    /// This Mac's setting when the page opened with the imported proxy.
    @ObservationIgnored private var imported: MacProxySetting?
    @ObservationIgnored private var editors: [ProxyMachine: ProxyEditor] = [:]

    package init() {}

    /// The page opened: an imported proxy is told this once, and not on the next opening.
    package func appeared(_ source: any AgentProxyEditing) {
        guard source.mac.imported else {
            showsImport = false
            imported = nil
            return
        }
        showsImport = true
        imported = MacProxySetting(mode: source.mac.mode, fields: source.mac.fields)
        source.forgetImport()
    }

    /// The page closed or another one shows: the fields typed are saved, the note goes.
    package func left() {
        for editor in editors.values { editor.commit() }
        showsImport = false
        imported = nil
    }

    /// Whether the note of the imported proxy shows under This Mac's mode: until its mode or fields change.
    package func showsImportNote(_ source: any AgentProxyEditing) -> Bool {
        guard showsImport, let imported else { return false }
        return source.mac.mode == .custom && source.mac.mode == imported.mode && source.mac.fields == imported.fields
    }

    /// The fields of `machine`, made on first use.
    package func editor(of machine: ProxyMachine, _ source: any AgentProxyEditing) -> ProxyEditor {
        if let editor = editors[machine] { return editor }
        let editor = ProxyEditor(machine: machine, source: source)
        editors[machine] = editor
        return editor
    }
}

/// Sizes of Settings › Proxy past those of Machines, whose list and panel it has: fields 360 and 220 wide, the panel's
/// hints up to 360.
enum ProxySettingsMetrics {
    static let wideField = Scale.length(360)
    static let narrowField = Scale.length(220)
    static let hintWidth = Scale.length(360)
    /// The wizard's fields: label 72, `column-gap: 10px`, `row-gap: 8px`, 22 in under the box's title.
    static let wizardLabel = Scale.length(72)
    static let wizardIndent = MachineMetrics.check + DesignTokens.Space.s8
}

/// Settings › Proxy: This Mac and the servers on the left, the proxy of the one picked on the right.
struct SettingsProxyPage: View {
    var model: SettingsModel
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        if let source = model.agentProxy {
            VStack(spacing: 0) {
                head
                HStack(spacing: 0) {
                    list(source)
                    ProxyPane(
                        source: source,
                        page: model.proxyPage,
                        machine: shown,
                        editor: model.proxyPage.editor(of: proxyMachine, source)
                    )
                    .id(shown.name)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .frame(maxHeight: .infinity)
            }
            .background(Theme.Color.surfaceChrome.color)
            .onAppear { model.proxyPage.appeared(source) }
        }
    }

    private var thisMac: MachineSummary {
        model.machines?.thisMac ?? MachineSummary(name: "This Mac", address: "", kind: .thisMac)
    }

    private var servers: [MachineSummary] { model.machines?.servers ?? [] }

    /// The machine picked: a server gone leaves This Mac.
    private var shown: MachineSummary {
        model.proxyPage.selected.flatMap { name in servers.first { $0.name == name } } ?? thisMac
    }

    private var proxyMachine: ProxyMachine {
        shown.kind == .thisMac ? .thisMac : .server(shown.name)
    }

    private var head: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s4) {
            Text(SettingsPage.proxy.title).font(fonts.title).foregroundStyle(Theme.Color.textPrimary.color)
            Text(ProxyWords.lead)
                .font(fonts.small)
                .lineSpacing(ConnectionsMetrics.headLineSpacing)
                .foregroundStyle(Theme.Color.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: ConnectionsMetrics.headDescriptionWidth, alignment: .leading)
        }
        .padding(FlowsSettingsMetrics.headInsets)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .bottom) { Theme.Color.borderDivider.color.frame(height: 1) }
        .id(SettingsKey.proxyList.rawValue)
    }

    /// The machines, without Connect a server…: servers are added in Machines.
    private func list(_ source: any AgentProxyEditing) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                ProxyListRow(
                    machine: thisMac,
                    line: ProxyWords.listLine(mac: source.mac),
                    isSelected: shown == thisMac
                ) { pick(nil) }
                ForEach(servers) { server in
                    let setting = source.setting(ofServer: server.name)
                    let line = ProxyWords.listLine(server: setting, same: source.sameAsMac)
                    ProxyListRow(
                        machine: server,
                        line: line.text,
                        loopback: line.loopback,
                        isSelected: shown.name == server.name
                    ) { pick(server.name) }
                }
            }
            .padding(ConnectionsMetrics.listInsets)
            .chromeScrollers()
        }
        .frame(width: MachinesSettingsMetrics.listWidth)
        .frame(maxHeight: .infinity)
        .background(alignment: .trailing) { Theme.Color.borderDivider.color.frame(width: 1) }
        .background(Theme.Color.surfaceSidebar.color)
    }

    private func pick(_ server: String?) {
        model.openMenu = nil
        model.proxyPage.selected = server
    }
}

/// A machine of the list: its icon and name, its proxy under them, a server's status dot at the right edge.
private struct ProxyListRow: View {
    var machine: MachineSummary
    var line: String
    /// Whether the line ends in a yellow `· loopback`.
    var loopback = false
    var isSelected: Bool
    var pick: () -> Void
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        Button(action: pick) {
            HStack(spacing: DesignTokens.Space.s10) {
                MachineIcon(icon: machine.icon, color: isSelected ? Theme.Color.textBody : Theme.Color.textMuted)
                VStack(alignment: .leading, spacing: ConnectionsMetrics.rowLineGap) {
                    Text(machine.name).font(fonts.body).fontWeight(.medium)
                        .foregroundStyle((isSelected ? Theme.Color.textPrimary : Theme.Color.textBody).color)
                        .lineLimit(1)
                    // `· loopback` stays whole: the address before it gives way.
                    HStack(spacing: 0) {
                        Text(line).foregroundStyle(Theme.Color.textMuted.color)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if loopback {
                            Text(" · loopback").foregroundStyle(Theme.Color.statusWaiting.color).fixedSize()
                        }
                    }
                    .font(fonts.font(DesignTokens.Text.caption))
                }
                Spacer(minLength: 0)
                if machine.kind == .server {
                    MachineDot(health: machine.health).frame(width: MachinesSettingsMetrics.dotColumn)
                }
            }
            .padding(MachinesSettingsMetrics.rowInsets)
            .frame(minHeight: MachinesSettingsMetrics.rowHeight)
            .background(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                    .fill(isSelected ? Theme.Color.surfaceSelected.color : .clear)
            )
            .contentShape(Rectangle())
        }
        .settingsButtonStyle()
        .accessibilityLabel(machine.name)
        .accessibilityValue(line + (loopback ? " · loopback" : ""))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The proxy of one machine: its mode, what that gives, the Custom fields, Check.
private struct ProxyPane: View {
    var source: any AgentProxyEditing
    var page: ProxyPageState
    var machine: MachineSummary
    var editor: ProxyEditor
    @Environment(\.settingsFonts) private var fonts

    private var server: String? { machine.kind == .server ? machine.name : nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignTokens.Space.s12) {
                VStack(alignment: .leading, spacing: DesignTokens.Space.s6) {
                    Text(machine.name).font(fonts.title).foregroundStyle(Theme.Color.textPrimary.color)
                    headline
                }
                .padding(.bottom, DesignTokens.Space.s4)
                ProxyPanelRow(label: "Proxy") {
                    mode
                    under
                }
                if isCustom {
                    ProxyFields(editor: editor, server: server, layout: .panel)
                }
                ProxyPanelRow(label: "") {
                    ProxyCheckRow(
                        blocker: blocker,
                        says: server == nil ? nil : ProxyWords.offlineReason(machine),
                        status: ProxyWords.status(source.checkState(of: editor.machine), server: server)
                    ) { editor.check() }
                }
            }
            .padding(MachinesSettingsMetrics.paneInsets)
            .frame(maxWidth: .infinity, alignment: .leading)
            .chromeScrollers()
        }
    }

    private var headline: some View {
        HStack(spacing: DesignTokens.Space.s6) {
            if server == nil {
                StatusDot(style: .done)
                Text(ProxyWords.macHeadline).font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
            } else {
                MachineDot(health: machine.health)
                Text("\(ProxyWords.state(of: machine.health)) · \(machine.address)").font(fonts.small)
                    .foregroundStyle(Theme.Color.textMuted.color)
            }
        }
    }

    private var isCustom: Bool {
        guard let server else { return source.mac.mode == .custom }
        return source.setting(ofServer: server).mode == .custom
    }

    @ViewBuilder private var mode: some View {
        if let server {
            SettingsSegmented(
                options: ServerProxyMode.allCases.map { SettingsSegment(id: $0.rawValue, label: ProxyWords.title($0)) },
                selected: source.setting(ofServer: server).mode.rawValue
            ) { id in
                guard let mode = ServerProxyMode(rawValue: id) else { return }
                editor.commit()
                source.setServerMode(server, mode)
            }
        } else {
            SettingsSegmented(
                options: MacProxyMode.allCases.map { SettingsSegment(id: $0.rawValue, label: ProxyWords.title($0)) },
                selected: source.mac.mode.rawValue
            ) { id in
                guard let mode = MacProxyMode(rawValue: id) else { return }
                editor.commit()
                source.setMacMode(mode)
            }
        }
    }

    @ViewBuilder private var under: some View {
        if let server {
            let same = source.sameAsMac
            let mode = source.setting(ofServer: server).mode
            if let hint = ProxyWords.serverHint(server, mode: mode, same: same) { ProxyHint(text: hint) }
            if mode == .same, let warning = ProxyWords.loopbackWarning(server, same: same) {
                ProxyWarning(title: warning.title, text: warning.text)
            }
        } else {
            ProxyHint(text: ProxyWords.macHint(source.mac.mode))
            if page.showsImportNote(source) {
                MachineText.rich(ProxyWords.imported, fonts: fonts, base: fonts.small, mono: fonts.monoSmall)
                    .foregroundStyle(Theme.Color.textFaint.color)
            }
        }
    }

    /// Why Check is grey: Custom without an address that can be used.
    private var blocker: String? {
        guard isCustom else { return nil }
        return editor.value.problem?.words
    }
}

/// A row of the proxy panel: the label in a 140-point column, the control and what goes under it on the right.
struct ProxyPanelRow<Content: View>: View {
    var label: String
    @ViewBuilder var content: Content
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Text(label).font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                .frame(width: MachinesSettingsMetrics.labelWidth, alignment: .leading)
                .frame(minHeight: DesignTokens.Size.control)
            VStack(alignment: .leading, spacing: DesignTokens.Space.s6) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A muted hint under a control, a part in backticks in mono.
struct ProxyHint: View {
    var text: String
    var width: CGFloat = ProxySettingsMetrics.hintWidth
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        MachineText.rich(text, fonts: fonts, base: fonts.small, mono: fonts.monoSmall)
            .foregroundStyle(Theme.Color.textMuted.color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: width, alignment: .leading)
    }
}

/// A warning in a frame, as No systemd: the yellow `!` and its title, the sentence under it.
struct ProxyWarning: View {
    var title: String
    var text: String
    var width: CGFloat = ProxySettingsMetrics.hintWidth
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s4) {
            HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Space.s4) {
                Text("!").fontWeight(.bold).foregroundStyle(Theme.Color.statusWaiting.color)
                Text(title).foregroundStyle(Theme.Color.textPrimary.color)
            }
            .font(fonts.field)
            Text(text).font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(MachinesSettingsMetrics.bannerInsets)
        .frame(maxWidth: width, alignment: .leading)
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.md).strokeBorder(Theme.Color.borderControl.color)
        )
    }
}

/// Where the Custom fields stand: the panel of Settings › Proxy, or the setup of a server.
enum ProxyFieldsLayout {
    /// Labels 140 in the panel's column, fields as tall as the controls of Settings.
    case panel
    /// Labels 72 under the box's title, fields as tall as those of the setup.
    case wizard
}

/// Address, User, Password and Bypass of a Custom proxy: ↵ and leaving a field save them, Esc puts them back.
struct ProxyFields: View {
    var editor: ProxyEditor
    /// The server they are for, named under Password; `nil` for This Mac.
    var server: String?
    var layout: ProxyFieldsLayout
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        let value = editor.value
        VStack(alignment: .leading, spacing: layout == .panel ? DesignTokens.Space.s12 : DesignTokens.Space.s8) {
            row("Address") {
                ProxyField(
                    editor: editor,
                    field: \.address,
                    label: "Address",
                    placeholder: ProxyWords.addressPlaceholder,
                    width: ProxySettingsMetrics.wideField,
                    layout: layout,
                    problem: value.fieldProblem != nil
                )
                hint(ProxyWords.addressHint)
                if let problem = value.fieldProblem {
                    Text(problem.words).font(fonts.small).foregroundStyle(Theme.Color.statusError.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            row("User") {
                ProxyField(
                    editor: editor,
                    field: \.user,
                    label: "User",
                    placeholder: ProxyWords.optional,
                    width: ProxySettingsMetrics.narrowField,
                    layout: layout
                )
            }
            row("Password") {
                ProxyField(
                    editor: editor,
                    field: \.password,
                    label: "Password",
                    placeholder: ProxyWords.optional,
                    width: ProxySettingsMetrics.narrowField,
                    layout: layout,
                    secure: true
                )
                hint(layout == .panel ? ProxyWords.passwordHint(server: server) : ProxyWords.keychain)
            }
            row("Bypass") {
                ProxyField(
                    editor: editor,
                    field: \.bypass,
                    label: "Bypass",
                    placeholder: ProxyWords.bypassPlaceholder,
                    width: ProxySettingsMetrics.wideField,
                    layout: layout
                )
                hint(ProxyWords.bypassHint)
            }
        }
    }

    @ViewBuilder
    private func row<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        switch layout {
        case .panel:
            ProxyPanelRow(label: label, content: content)
        case .wizard:
            ProxyWizardRow(label: label, content: content)
        }
    }

    private func hint(_ text: String) -> some View {
        ProxyHint(text: text, width: layout == .panel ? ProxySettingsMetrics.hintWidth : ProxySettingsMetrics.wideField)
    }
}

/// A row of the fields in the setup: the label 72 wide in the field font, the field and its hints 4 under it.
struct ProxyWizardRow<Content: View>: View {
    var label: String
    @ViewBuilder var content: Content
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        HStack(alignment: .top, spacing: DesignTokens.Space.s10) {
            Text(label).font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                .frame(width: ProxySettingsMetrics.wizardLabel, alignment: .leading)
                .frame(minHeight: label.isEmpty ? 0 : DesignTokens.Size.field)
            VStack(alignment: .leading, spacing: DesignTokens.Space.s4) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// One field of a Custom proxy: what is typed goes to its editor, ↵ and leaving it save, Esc puts it back.
private struct ProxyField: View {
    var editor: ProxyEditor
    var field: WritableKeyPath<ProxyDraft, String>
    /// Its name for VoiceOver and the scenarios.
    var label: String
    var placeholder: String
    var width: CGFloat
    var layout: ProxyFieldsLayout
    var problem = false
    var secure = false
    @FocusState private var focused: Bool
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        let text = Binding(get: { editor.value[keyPath: field] }, set: { editor.type($0, into: field) })
        let prompt = Text(placeholder).foregroundStyle(Theme.Color.textMuted.color)
        Group {
            if secure {
                SecureField("", text: text, prompt: prompt)
            } else {
                TextField("", text: text, prompt: prompt)
            }
        }
        .textFieldStyle(.plain)
        .font(fonts.mono)
        .foregroundStyle(Theme.Color.textPrimary.color)
        .focused($focused)
        .accessibilityLabel(label)
        .padding(.horizontal, DesignTokens.Space.s10)
        .frame(height: layout == .panel ? DesignTokens.Size.control : DesignTokens.Size.field)
        .frame(maxWidth: width)
        .modifier(SettingsFieldBackground(focused: focused, problem: problem))
        .onChange(of: focused) { _, isFocused in if !isFocused { editor.commit() } }
        .onSubmit { editor.commit() }
        .onExitCommand {
            editor.revert()
            focused = false
        }
        // A field gone while typed in, such as with another machine picked, keeps what was typed.
        .onDisappear { editor.commit() }
    }
}

/// Check and how it went: the link, grey while it can't run or runs, with why on hover; then the status line, or why
/// in words where the server is not connected.
struct ProxyCheckRow: View {
    /// Why Check can't run, its tooltip.
    var blocker: String?
    /// Why it can't run, said beside it: the server is not connected.
    var says: String?
    var status: ProxyStatus?
    /// The row as tall as the setup's fields, beside them.
    var height: CGFloat = DesignTokens.Size.control
    var check: () -> Void
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        let why = says ?? blocker
        HStack(spacing: DesignTokens.Space.s8) {
            if why != nil || status?.dot == .working {
                Text("Check").font(fonts.field).foregroundStyle(Theme.Color.textDisabled.color)
                    .help(why ?? "")
            } else {
                SettingsLink(title: "Check", font: fonts.field, hovers: true, action: check)
                    .accessibilityLabel("Check")
            }
            if let says {
                Text(says).font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
            } else if let status {
                ProxyStatusLine(status: status)
            }
        }
        .frame(height: height)
    }
}

/// A check's status: a dot, the words in its colour, muted mono words after them.
struct ProxyStatusLine: View {
    var status: ProxyStatus
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        HStack(spacing: DesignTokens.Space.s6) {
            switch status.dot {
            case .working: PulsingDot(color: Theme.Color.statusWorking.color, diameter: Metrics.dotMedium)
            case .ok, .error, .idle:
                Circle().fill(color.color).frame(width: Metrics.dotMedium, height: Metrics.dotMedium)
            }
            Text(status.words).font(fonts.small).foregroundStyle(wordsColor.color)
                .fixedSize(horizontal: false, vertical: true)
            if let meta = status.meta {
                Text(meta).font(fonts.monoSmall).foregroundStyle(Theme.Color.textMuted.color).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var color: RGBA {
        switch status.dot {
        case .working: Theme.Color.statusWorking
        case .ok: Theme.Color.statusDone
        case .error: Theme.Color.statusError
        case .idle: Theme.Color.statusIdle
        }
    }

    private var wordsColor: RGBA {
        switch status.dot {
        case .ok, .error: color
        case .working, .idle: Theme.Color.textMuted
        }
    }
}
