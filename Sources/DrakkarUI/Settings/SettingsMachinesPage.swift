import AppKit
import DrakkarCore
import SwiftUI

/// Sizes of Settings › Machines: the list 300 wide with rows at least 44 tall, the panel `padding: 18px 24px` with
/// a 140-point label column and rows `padding: 9px 0`; banners `padding: 10px 12px`.
enum MachinesSettingsMetrics {
    static let listWidth = Scale.length(300)
    static let rowHeight = Scale.length(44)
    static let rowInsets = EdgeInsets(
        top: Scale.length(4),
        leading: Scale.length(10),
        bottom: Scale.length(4),
        trailing: Scale.length(10)
    )
    static let paneInsets = EdgeInsets(
        top: Scale.length(18),
        leading: Scale.length(24),
        bottom: Scale.length(18),
        trailing: Scale.length(24)
    )
    static let labelWidth = Scale.length(140)
    static let factPadding = Scale.length(9)
    static let bannerInsets = EdgeInsets(
        top: Scale.length(10),
        leading: Scale.length(12),
        bottom: Scale.length(10),
        trailing: Scale.length(12)
    )
    static let progressHeight: CGFloat = 4
    static let dotColumn = Scale.length(16)
}

/// Settings › Machines: this Mac and the servers on the left, the one picked on the right.
struct SettingsMachinesPage: View {
    var model: SettingsModel
    @Environment(\.settingsFonts) private var fonts
    /// The server whose row's menu is open, and where on the page.
    @State private var rowMenu: MachineRowMenu?
    @State private var menuHeight: CGFloat = 0

    /// The page's coordinate space, for the menu opened at the pointer.
    nonisolated static let space = "machines.page"
    /// The id of the row's menu in ``SettingsModel/openMenu``.
    static let rowMenuID = "machines.row"

    var body: some View {
        if let machines = model.machines {
            VStack(spacing: 0) {
                head
                HStack(spacing: 0) {
                    list(machines)
                    Group {
                        if machines.hasServers || machines.selected == machines.thisMac.name {
                            MachinePane(
                                machines: machines,
                                machine: machines.shown,
                                proxy: proxyRow(of: machines.shown)
                            ) { model.showProxy(of: $0) }
                            .id(machines.shown.name)
                        } else {
                            empty(machines)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .frame(maxHeight: .infinity)
            }
            .overlay(alignment: .topLeading) { contextMenu(machines) }
            .coordinateSpace(.named(Self.space))
            .background(Theme.Color.surfaceChrome.color)
        }
    }

    /// The Proxy row of a server's panel, as Settings › Proxy has it.
    private func proxyRow(of machine: MachineSummary) -> MachineFactRow? {
        guard machine.kind == .server, let source = model.agentProxy else { return nil }
        return ProxyWords.factRow(
            machine.name,
            setting: source.setting(ofServer: machine.name),
            resolved: source.resolved(ofServer: machine.name),
            check: source.checkState(of: .server(machine.name))
        )
    }

    // MARK: - Menu at the pointer

    @ViewBuilder
    private func contextMenu(_ machines: MachinesModel) -> some View {
        if let menu = rowMenu, model.openMenu == Self.rowMenuID, machines.machine(named: menu.machine) != nil {
            GeometryReader { page in
                SettingsMenu(items: Self.rowMenuItems, width: ConnectionsMetrics.rowMenuWidth, leadingSlot: true) {
                    pick($0, on: menu.machine, machines)
                }
                .fixedSize()
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: {
                    menuHeight = $0
                }
                .opacity(menuHeight > 0 ? 1 : 0)
                .offset(
                    SettingsFlowsPage.contextOrigin(
                        at: menu.point,
                        size: CGSize(width: ConnectionsMetrics.rowMenuWidth, height: menuHeight),
                        in: page.size
                    )
                )
            }
        }
    }

    /// The menu of a server's row: Rename… types over its name on its page; Remove machine… asks what goes with it,
    /// offline too, as it may wait for the host to stop.
    static let rowMenuItems = [
        SettingsMenuItem(id: "rename", label: "Rename…", icon: Icon.pencil.pathData),
        SettingsMenuItem(
            id: "remove",
            label: "Remove machine…",
            isDanger: true,
            startsSection: true,
            icon: Icon.trash.pathData
        ),
    ]

    private func pick(_ id: String, on machine: String, _ machines: MachinesModel) {
        model.openMenu = nil
        rowMenu = nil
        switch id {
        case "rename":
            machines.selected = machine
            // A request again while one stands: the field takes it as new.
            machines.renameRequest = nil
            Task { machines.renameRequest = machine }
        case "remove":
            machines.askToRemove(machine)
        default:
            break
        }
    }

    private func openMenu(of machine: MachineSummary, at point: CGPoint, _ machines: MachinesModel) {
        machines.selected = machine.name
        rowMenu = MachineRowMenu(machine: machine.name, point: point)
        model.openMenu = Self.rowMenuID
    }

    private var head: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s4) {
            Text(SettingsPage.machines.title).font(fonts.title).foregroundStyle(Theme.Color.textPrimary.color)
            Text(
                "Where agents run: this Mac and your Linux servers. Drakkar connects over ssh, installs and updates "
                    + "Drakkar and agents there. Agents on a server keep working while this Mac sleeps."
            )
            .font(fonts.small)
            .lineSpacing(ConnectionsMetrics.headLineSpacing)
            .foregroundStyle(Theme.Color.textMuted.color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: ConnectionsMetrics.headDescriptionWidth, alignment: .leading)
        }
        .padding(FlowsSettingsMetrics.headInsets)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .bottom) { Theme.Color.borderDivider.color.frame(height: 1) }
        .id(SettingsKey.machineList.rawValue)
    }

    private func list(_ machines: MachinesModel) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(machines.all) { machine in
                        MachineListRow(
                            machine: machine,
                            tooltip: machine.kind == .server
                                ? machine.tooltip(machines.details[machine.name] ?? MachineDetail()) : "",
                            isSelected: machine.name == machines.shown.name
                                && (machines.hasServers || machines.selected == machine.name)
                        ) {
                            model.openMenu = nil
                            machines.selected = machine.name
                        }
                        .overlay {
                            // This Mac has nothing to rename or remove.
                            if machine.kind == .server {
                                GeometryReader { geometry in
                                    FlowRowMenuArea(label: "Menu for \(machine.name)") { point in
                                        let origin = geometry.frame(in: .named(Self.space)).origin
                                        openMenu(
                                            of: machine,
                                            at: CGPoint(x: origin.x + point.x, y: origin.y + point.y),
                                            machines
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(ConnectionsMetrics.listInsets)
                .chromeScrollers()
            }
            FlowFooter {
                FlowBorderedButton {
                    machines.perform(.connectServer)
                } label: {
                    HStack(spacing: DesignTokens.Space.s6) {
                        SettingsIcon(data: Icon.plus.pathData)
                            .icon(size: FlowsSettingsMetrics.smallIcon, color: Theme.Color.textBody.color)
                        Text("Connect a server…").font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .frame(width: MachinesSettingsMetrics.listWidth)
        .frame(maxHeight: .infinity)
        .background(alignment: .trailing) { Theme.Color.borderDivider.color.frame(width: 1) }
        .background(Theme.Color.surfaceSidebar.color)
    }

    private func empty(_ machines: MachinesModel) -> some View {
        VStack(spacing: ConnectionsMetrics.emptyGap) {
            MachineIcon(icon: .server, color: Theme.Color.borderControl, size: MachineMetrics.emptyIcon)
                .padding(.bottom, DesignTokens.Space.s6)
            Text("No servers yet").font(fonts.title).foregroundStyle(Theme.Color.textPrimary.color)
            Text(
                "Connect a Linux server you can ssh into. Drakkar sets it up, and agents there keep working while "
                    + "this Mac sleeps."
            )
            .font(fonts.body)
            .foregroundStyle(Theme.Color.textMuted.color)
            .multilineTextAlignment(.center)
            .frame(maxWidth: ConnectionsMetrics.emptyTextWidth)
            MachineButton(title: "Connect a server…", kind: .primary) { machines.perform(.connectServer) }
                .padding(.top, ConnectionsMetrics.emptyButtonsTop)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A machine of the list: its icon, name and address, the status dot in the column at the right edge.
private struct MachineListRow: View {
    var machine: MachineSummary
    /// The status in a sentence, over the row and its dot: `Offline since 14:02`.
    var tooltip: String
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
                    Text(machine.address)
                        .font(machine.kind == .server ? fonts.monoSmall : fonts.font(DesignTokens.Text.caption))
                        .foregroundStyle(Theme.Color.textMuted.color)
                        .lineLimit(1)
                        .truncationMode(.middle)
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
        .help(tooltip)
        .accessibilityLabel(machine.name)
        .accessibilityValue(machine.health.word)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The panel of one machine: its name with Remove machine, its status, a box when something is wrong, its facts, Sync.
private struct MachinePane: View {
    var machines: MachinesModel
    var machine: MachineSummary
    /// A server's Proxy row, after Claude sign-in.
    var proxy: MachineFactRow?
    /// Change… of the Proxy row: Settings › Proxy with the server picked.
    var openProxy: (String) -> Void
    @Environment(\.settingsFonts) private var fonts

    private var detail: MachineDetail { machines.details[machine.name] ?? MachineDetail() }
    /// Actions wait for the machine's host to be connected: until then its links and switches are grey.
    private var takesActions: Bool { machine.takesActions }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignTokens.Space.s12) {
                VStack(alignment: .leading, spacing: DesignTokens.Space.s6) {
                    // Remove machine… is in the menu of the server's row in the list.
                    name
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: DesignTokens.Space.s6) {
                        if machine.kind == .server {
                            MachineDot(health: machine.health)
                        } else {
                            StatusDot(style: .done)
                        }
                        Text(machine.headline(detail)).font(fonts.small)
                            .foregroundStyle(Theme.Color.textMuted.color)
                    }
                }
                .padding(.bottom, DesignTokens.Space.s4)
                if let banner = machine.banner(detail) { bannerView(banner) }
                VStack(spacing: 0) {
                    // Lines only between rows: the last one closes nothing.
                    let rows = machine.rows(detail, proxy: proxy)
                    ForEach(rows) { row in factRow(row, divided: row.id != rows.last?.id || detail.sync != nil) }
                    // A setup not finished has the row too: turned on there, the connections go once the host
                    // is up.
                    if let sync = detail.sync { syncRow(sync) }
                }
                if detail.lowDisk {
                    warning(
                        title: "Low on disk space",
                        text: "Agents keep running, but new workspaces, clones and updates can fail. Free up space on "
                            + "\(machine.name)."
                    )
                }
                if detail.noSystemd {
                    warning(
                        title: "No systemd",
                        text: "Without systemd, Drakkar on the server and its sessions stop when you log out there."
                    )
                }
                if machine.kind == .thisMac {
                    Text("This Mac can't be removed. Keep awake while agents work — Settings › General.")
                        .font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
                }
            }
            .padding(MachinesSettingsMetrics.paneInsets)
            .frame(maxWidth: .infinity, alignment: .leading)
            .chromeScrollers()
        }
    }

    /// The machine's name: a server's is typed over in place, ↵ saving it and Esc putting it back.
    @ViewBuilder private var name: some View {
        if machine.kind == .server {
            FlowInlineField(
                value: machine.name,
                placeholder: "Name",
                font: fonts.title,
                color: Theme.Color.textPrimary,
                focusRequest: machines.renameRequest == machine.name,
                keyHints: FlowsSettingsMetrics.renameHints,
                problem: { [machines, machine] in machines.nameProblem($0, renaming: machine.name) },
                accessibilityName: "Name",
                commit: { [machines, machine] in machines.perform(.rename(machine.name, to: $0)) }
            )
        } else {
            Text(machine.name).font(fonts.title).foregroundStyle(Theme.Color.textPrimary.color)
        }
    }

    @ViewBuilder
    private func bannerView(_ banner: MachineBanner) -> some View {
        if banner.isStrip, let action = banner.action {
            stripView(banner.text, action: action)
        } else if case .output(let output) = banner.look {
            outputView(banner.text, output: output, action: banner.action)
        } else {
            boxView(banner)
        }
    }

    /// A box of one line: the sentence muted, its link at the end.
    private func stripView(_ text: String, action: MachineFactRow.Link) -> some View {
        HStack(alignment: .center, spacing: DesignTokens.Space.s8) {
            Text(text).font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            linkButton(action).fixedSize()
        }
        .padding(.vertical, MachineMetrics.bannerPadding.height)
        .padding(.horizontal, MachineMetrics.bannerPadding.width)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.md)
                .strokeBorder(Theme.Color.borderControl.color)
        )
    }

    /// A failure with what the server printed, as a git error shows one: the red line on the panel's background, the
    /// output in the terminal block with Copy, the action under them.
    private func outputView(_ text: String, output: String, action: MachineFactRow.Link?) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s6) {
            Text(text).font(fonts.small).foregroundStyle(Theme.Color.statusError.color)
                .fixedSize(horizontal: false, vertical: true)
            CommandBox(text: output)
            if let action {
                MachineButton(title: action.title, kind: .primary, small: true) { machines.perform(action.action) }
                    .padding(.top, DesignTokens.Space.s2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func boxView(_ banner: MachineBanner) -> some View {
        let isError = banner.look == .error
        return VStack(alignment: .leading, spacing: DesignTokens.Space.s6) {
            if let title = banner.title {
                Text(title).font(fonts.field)
                    .foregroundStyle((isError ? Theme.Color.statusError : Theme.Color.textPrimary).color)
            }
            if let share = banner.share {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.Color.surfacePressed.color)
                        Capsule().fill(Theme.Color.statusWorking.color).frame(width: geometry.size.width * share)
                    }
                }
                .frame(height: MachinesSettingsMetrics.progressHeight)
            }
            Text(banner.text).font(fonts.small)
                .foregroundStyle((isError ? Theme.Color.textBody : Theme.Color.textMuted).color)
                .fixedSize(horizontal: false, vertical: true)
            if let action = banner.action {
                HStack(spacing: DesignTokens.Space.s12) {
                    MachineButton(
                        title: action.title,
                        kind: isError || banner.leads ? .primary : .secondary,
                        small: true
                    ) {
                        machines.perform(action.action)
                    }
                    if let other = banner.other {
                        // Not grey while the host is out of reach: it is what the box offers then.
                        Button {
                            machines.perform(other.action)
                        } label: {
                            Text(other.title).font(fonts.small).foregroundStyle(Theme.Color.accentText.color)
                        }
                        .settingsButtonStyle()
                    }
                }
                .padding(.top, DesignTokens.Space.s2)
            }
        }
        .padding(MachinesSettingsMetrics.bannerInsets)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.md)
                .fill(isError ? Theme.Color.statusErrorFill.color : .clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.md)
                .strokeBorder((isError ? Theme.Color.statusError : Theme.Color.borderControl).color)
        )
    }

    private func factRow(_ row: MachineFactRow, divided: Bool) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Text(row.label).font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                .frame(width: MachinesSettingsMetrics.labelWidth, alignment: .leading)
            VStack(alignment: .leading, spacing: DesignTokens.Space.s2) {
                ForEach(Array(row.lines.enumerated()), id: \.offset) { index, line in
                    if let link = row.lineLinks.indices.contains(index) ? row.lineLinks[index] : nil {
                        HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Space.s8) {
                            spans(line).layoutPriority(1)
                            linkButton(link).fixedSize()
                        }
                    } else {
                        spans(line)
                    }
                }
                if let status = row.status { ProxyStatusLine(status: status) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: DesignTokens.Space.s12) {
                ForEach(row.links, id: \.title) { link in linkButton(link) }
            }
        }
        .padding(.vertical, MachinesSettingsMetrics.factPadding)
        .background(alignment: .bottom) { Theme.Color.borderDivider.color.frame(height: divided ? 1 : 0) }
    }

    /// A link of the panel: grey and still while the machine's host is not connected, but Change… of the proxy,
    /// which This Mac keeps.
    private func linkButton(_ link: MachineFactRow.Link) -> some View {
        var proxyOf: String?
        if case .changeProxy(let name) = link.action { proxyOf = name }
        let works = takesActions || proxyOf != nil
        return Button {
            if let proxyOf { openProxy(proxyOf) } else { machines.perform(link.action) }
        } label: {
            Text(link.title).font(fonts.small).foregroundStyle(
                (works ? Theme.Color.accentText : Theme.Color.textFaint).color
            )
        }
        .settingsButtonStyle(enabled: works)
        .disabled(!works)
    }

    /// A value line; a piece with a tooltip of its own is laid out apart, so the tooltip shows only over it.
    @ViewBuilder
    private func spans(_ line: [MachineFactRow.Span]) -> some View {
        if line.contains(where: { $0.tip != nil }) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                ForEach(Array(line.enumerated()), id: \.offset) { _, span in
                    MachineText.spans([textSpan(span)], font: fonts.field).help(span.tip ?? "")
                }
            }
        } else {
            MachineText.spans(line.map(textSpan), font: fonts.field)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func textSpan(_ span: MachineFactRow.Span) -> MachineText.Span {
        switch span.look {
        case .body: .init(text: span.text, color: Theme.Color.textBody)
        case .muted: .init(text: span.text, color: Theme.Color.textMuted)
        case .mono: .init(text: span.text, color: Theme.Color.textMuted, font: fonts.mono)
        case .ok: .init(text: span.text, color: Theme.Color.statusDone)
        case .bad: .init(text: span.text, color: Theme.Color.statusError)
        case .attention: .init(text: span.text, color: Theme.Color.statusWaiting)
        case .faint: .init(text: span.text, color: Theme.Color.textFaint)
        case .faintMono: .init(text: span.text, color: Theme.Color.textFaint, font: fonts.mono)
        }
    }

    private func syncRow(_ sync: SyncFacts) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Text("Sync").font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                .frame(width: MachinesSettingsMetrics.labelWidth, alignment: .leading)
            VStack(alignment: .leading, spacing: DesignTokens.Space.s8) {
                VStack(alignment: .leading, spacing: DesignTokens.Space.s2) {
                    HStack(spacing: DesignTokens.Space.s6) {
                        SettingsSwitch(text: "Sync connections", isOn: sync.connections, isEnabled: takesActions) {
                            machines.perform(.setSyncConnections(machine.name, !sync.connections))
                        }
                        if sync.connections, let synced = sync.synced {
                            Text("· \(synced) synced").font(fonts.small).foregroundStyle(
                                Theme.Color.textMuted.color
                            )
                        }
                    }
                    Text(
                        "Your connections' values reach the server, readable only by your user there. Turning it off "
                            + "deletes them on the server; its agents and automations then run without connections."
                    )
                    .font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
                    .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: DesignTokens.Space.s2) {
                    SettingsSwitch(text: "Sync Claude instructions", isOn: sync.instructions, isEnabled: takesActions) {
                        machines.perform(.setSyncInstructions(machine.name, !sync.instructions))
                    }
                    Text("Your CLAUDE.md, skills, agents and commands on this Mac reach the server.")
                        .font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, MachinesSettingsMetrics.factPadding)
    }

    private func warning(title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s4) {
            HStack(spacing: DesignTokens.Space.s4) {
                Text("!").fontWeight(.bold).foregroundStyle(Theme.Color.statusWaiting.color)
                Text(title).foregroundStyle(Theme.Color.textPrimary.color)
            }
            .font(fonts.field)
            Text(text).font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(MachinesSettingsMetrics.bannerInsets)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.md).strokeBorder(Theme.Color.borderControl.color)
        )
    }
}

/// Remove machine: what Drakkar stops showing, what the user may also delete on the server.
struct RemoveMachineView: View {
    var machines: MachinesModel
    var name: String
    @Environment(\.settingsFonts) private var fonts

    private var detail: MachineDetail { machines.details[name] ?? MachineDetail() }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Remove \(name)?").font(fonts.title).foregroundStyle(Theme.Color.textPrimary.color)
                .padding(.horizontal, DesignTokens.Space.s16)
                .frame(height: Metrics.dialogTitleHeight)
            Theme.Color.borderDivider.color.frame(height: 1)
            MachineCardBody {
                VStack(alignment: .leading, spacing: MachineMetrics.blockGap) {
                    Text(intro).font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                        .fixedSize(horizontal: false, vertical: true)
                    VStack(alignment: .leading, spacing: DesignTokens.Space.s2) {
                        CheckLine(title: "Stop Drakkar on the server", note: nil, isOn: choice.stopHost) {
                            machines.toggleStopHost()
                        }
                        if detail.workingAgents > 0 {
                            MachineText.spans(
                                [
                                    .init(
                                        text:
                                            "\(detail.workingAgents) agent\(detail.workingAgents == 1 ? " is" : "s are") working",
                                        color: Theme.Color.statusWaiting
                                    ),
                                    .init(text: " on the server; they stop.", color: Theme.Color.textMuted),
                                ],
                                font: fonts.small
                            )
                            .padding(.leading, MachineMetrics.check + DesignTokens.Space.s8)
                        }
                    }
                    CheckLine(
                        title: "Delete Drakkar's files on the server",
                        note: Self.deleteNote(homeSharedWith: detail.homeSharedWith),
                        isOn: choice.deleteHostFolder,
                        isEnabled: choice.stopHost
                    ) { machines.toggleDeleteHostFolder() }
                    if !detail.projects.isEmpty {
                        Text("Project folders stay: \(detail.projects.map(\.path).joined(separator: ", ")).")
                            .font(fonts.field).foregroundStyle(Theme.Color.textMuted.color)
                    }
                    stopState
                }
                .padding(.horizontal, DesignTokens.Space.s16)
                .padding(.top, MachineMetrics.bodyTop)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .disabled(machines.removal == .stopping)
            footer
        }
        .frame(width: MachineMetrics.removeWidth)
        .background(Theme.Color.surfaceChrome.color)
    }

    private var choice: RemoveMachineChoice { machines.removeChoice }

    /// The stop under way, or why it did not happen with Retry and Remove without stopping.
    @ViewBuilder private var stopState: some View {
        switch machines.removal {
        case .stopping:
            HStack(spacing: DesignTokens.Space.s10) {
                Spinner()
                Text("Stopping Drakkar on the server…").font(fonts.field)
                    .foregroundStyle(Theme.Color.textBody.color)
            }
        case .stopFailed(let failure):
            ProblemBox(
                reason: "Couldn't stop Drakkar on the server: \(failure.words).",
                detail: "The server stays in the list. Remove without stopping leaves \(leftThere)."
            ) {
                MachineButton(title: "Retry", kind: .primary, small: true) { machines.confirmRemove() }
                    .keyboardShortcut(.return, modifiers: [])
                MachineButton(title: "Remove without stopping", small: true) { machines.removeWithoutStopping() }
            }
        case nil:
            EmptyView()
        }
    }

    /// What Remove without stopping leaves on the server: `Drakkar and its 2 agents running there, and its files in
    /// place`.
    private var leftThere: String {
        let agents = detail.workingAgents
        let running = agents > 0 ? "Drakkar and its \(agents) agent\(agents == 1 ? "" : "s")" : "Drakkar"
        return running + " running there" + (choice.deleteHostFolder ? ", and its files in place" : "")
    }

    @ViewBuilder private var footer: some View {
        switch machines.removal {
        case .stopping:
            CardFooter(hints: []) {
                EmptyView()
            } buttons: {
                MachineButton(title: "Cancel", kind: .plain, isEnabled: false) {}
                MachineButton(title: "Remove", kind: .primary, isEnabled: false) {}
            }
        case .stopFailed:
            CardFooter(hints: [KeyHint("↵", "retry"), KeyHint("Esc", "cancel")]) {
                EmptyView()
            } buttons: {
                MachineButton(title: "Cancel", kind: .plain) { machines.cancelRemove() }
            }
        case nil:
            CardFooter(hints: [KeyHint("⌘↵", "remove"), KeyHint("Esc", "cancel")]) {
                EmptyView()
            } buttons: {
                MachineButton(title: "Cancel", kind: .plain) { machines.cancelRemove() }
                MachineButton(title: "Remove", kind: .danger) { machines.confirmRemove() }
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
    }

    /// What Delete Drakkar's files deletes: all of `~/.drakkar-host`, or only the server's part of it on a home
    /// `homeSharedWith` other servers share.
    static func deleteNote(homeSharedWith others: Int) -> String {
        guard others > 0 else {
            return "~/.drakkar-host: its agents, their sign-in, secrets and session index. Only with Stop."
        }
        let servers = others == 1 ? "1 other server" : "\(others) other servers"
        return "Only this server's part of ~/.drakkar-host: its runs, Inbox and caches. The home is shared with "
            + "\(servers), so the agents' sign-in, secrets and session index stay. Only with Stop."
    }

    private var intro: String {
        let projects = detail.projects.map(\.name)
        // `drakkar, backend and sundial`.
        let named =
            projects.count > 1
            ? projects.dropLast().joined(separator: ", ") + " and " + projects[projects.count - 1]
            : projects.first ?? ""
        let who = projects.isEmpty ? "Drakkar stops" : "\(named) stop"
        return "\(who) showing the server's workspaces, sessions and automations. Nothing on the server is deleted "
            + "unless you tick it:"
    }
}

/// The menu of a server's row: the server and where on the page it opened.
private struct MachineRowMenu {
    var machine: String
    var point: CGPoint
}
