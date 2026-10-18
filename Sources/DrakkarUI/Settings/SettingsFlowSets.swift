import DrakkarCore
import DrakkarState
import SwiftUI

/// What a set's row and fields do through the page.
struct FlowSetActions {
    /// Saves the set's switch, name or about.
    var save: (FlowSet) -> Void
    /// Takes the set away, its lines staying in their groups.
    var ungroup: (FlowSet) -> Void
    /// Asks before taking the set away with its lines.
    var delete: (FlowSet) -> Void
    var export: (FlowSet) -> Void
}

/// A set of SETS: its switch, its name and what it holds, its ⋯ menu; expanded, its lines in groups
/// right of a dashed line; open, its Name and About.
struct FlowSetBlockView: View {
    var model: SettingsModel
    var flow: Flow
    var block: FlowSetBlock
    var actions: FlowLineActions
    var setActions: FlowSetActions
    /// The set as last saved from here: a second field saved before the flow reloads builds on it.
    @State private var current: FlowSet
    @Environment(\.settingsFonts) private var fonts

    init(model: SettingsModel, flow: Flow, block: FlowSetBlock, actions: FlowLineActions, setActions: FlowSetActions) {
        self.model = model
        self.flow = flow
        self.block = block
        self.actions = actions
        self.setActions = setActions
        _current = State(initialValue: block.set)
    }

    private var state: FlowsPageState { model.flowsPage }
    private var set: FlowSet { block.set }
    private var isDraft: Bool { flow.set(set.id) == nil }
    private var isOpen: Bool { state.openSet == set.id }
    private var isExpanded: Bool { state.isExpanded(set.id, in: flow.slug) }
    private var menu: String { FlowBlockMenu.prefix + set.id }
    private var addMenu: String { menu + FlowBlockMenu.addSuffix }
    private var isMenuOpen: Bool { model.openMenu == menu || model.openMenu == addMenu }
    /// An expanded set says what it is for under its name; then its lines tell what it holds, so the
    /// summary goes.
    private var showsAbout: Bool { isExpanded && !set.about.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                head.zIndex(isMenuOpen ? 1 : 0)
                if isOpen {
                    fields
                } else if showsAbout {
                    Text(set.about)
                        .font(fonts.small)
                        .foregroundStyle(Theme.Color.textMuted.color)
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(set.about)
                        .padding(.leading, FlowsSettingsMetrics.setAboutLeading)
                        .padding(.trailing, FlowsSettingsMetrics.rowLeading)
                        .padding(.bottom, DesignTokens.Space.s4)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                    .fill(isOpen ? Theme.Color.surfaceChrome.color : Color.clear)
            )
            .zIndex(isMenuOpen ? 1 : 0)
            if isExpanded, !block.sections.isEmpty {
                FlowSetLines {
                    ForEach(block.sections) { section in
                        FlowSubgroupTitle(group: section.group)
                        ForEach(keyedRows(section), id: \.key) { keyed in
                            FlowLineRow(model: model, flow: flow, row: keyed.row, actions: actions, inSet: true)
                                .zIndex(state.openLine == keyed.row.line.id ? 1 : 0)
                        }
                    }
                }
            }
        }
        .onChange(of: block.set) { _, new in current = new }
    }

    private func keyedRows(_ section: FlowSection) -> [FlowKeyedRow] {
        section.rows.map { FlowKeyedRow(row: $0, flow: flow.slug, state: state) }
    }

    private var head: some View {
        HStack(spacing: DesignTokens.Space.s12) {
            Button {
                var toggled = current
                toggled.enabled.toggle()
                current = toggled
                setActions.save(toggled)
            } label: {
                SettingsSwitchTrack(isOn: set.enabled, isEnabled: !isDraft).contentShape(Rectangle())
            }
            .settingsButtonStyle(enabled: !isDraft)
            .disabled(isDraft)
            .frame(width: FlowsSettingsMetrics.switchColumn)
            .help(set.enabled ? "Turn off every line of the set; each keeps its own switch" : "Turn the set on")
            .accessibilityLabel(set.name.isEmpty ? "New set" : set.name)
            .accessibilityAddTraits(.isToggle)
            .accessibilityValue(set.enabled ? "on" : "off")
            HStack(spacing: DesignTokens.Space.s8) {
                FlowChevron(isExpanded: isExpanded) { state.toggleExpanded(set.id, in: flow.slug) }
                Button {
                    model.openMenu = nil
                    state.toggleExpanded(set.id, in: flow.slug)
                } label: {
                    Text(set.name.isEmpty ? "New set — give it a name" : set.name)
                        .font(fonts.body)
                        .fontWeight(.semibold)
                        .foregroundStyle((set.name.isEmpty ? Theme.Color.textFaint : Theme.Color.textPrimary).color)
                        .lineLimit(1)
                        .frame(
                            maxWidth: .infinity,
                            minHeight: FlowsSettingsMetrics.setRowMinHeight,
                            alignment: .leading
                        )
                        .contentShape(Rectangle())
                }
                .settingsButtonStyle()
                .help(isExpanded ? "Hide its lines" : "Show its lines")
                .accessibilityAddTraits(isOpen ? .isSelected : [])
            }
            HStack(spacing: DesignTokens.Space.s10) {
                if !showsAbout {
                    Text(FlowsPage.summary(of: block))
                        .font(fonts.small)
                        .foregroundStyle(Theme.Color.textMuted.color)
                        .lineLimit(1)
                }
                if !isDraft {
                    FlowMoreButton(isOpen: isMenuOpen, owner: set.name) { model.openMenu = isMenuOpen ? nil : menu }
                        .help("Add to it, export it, ungroup or delete it")
                        .settingsMenu(
                            isOpen: isMenuOpen,
                            alignment: .topTrailing,
                            below: FlowsSettingsMetrics.moreSize.height
                        ) {
                            if model.openMenu == addMenu {
                                SettingsMenu(items: FlowDetailMenus.addItems, width: FlowsSettingsMetrics.addMenuWidth)
                                { id in
                                    model.openMenu = nil
                                    guard let addition = FlowDetailMenus.addition(id) else { return }
                                    state.add(addition, to: flow.slug, set: set.id)
                                }
                            } else {
                                SettingsMenu(items: menuItems, width: FlowsSettingsMetrics.setMenuWidth, pick: act)
                            }
                        }
                }
            }
        }
        .padding(.horizontal, FlowsSettingsMetrics.rowLeading)
        .padding(.vertical, DesignTokens.Space.s2)
    }

    private var menuItems: [SettingsMenuItem] {
        [
            SettingsMenuItem(
                id: "rename",
                label: "Rename…",
                note: "its name and about",
                noteBelow: true
            ),
            SettingsMenuItem(
                id: "add",
                label: "+ Add to \(set.name)",
                note: "a line of any kind, inside this set",
                noteBelow: true
            ),
            SettingsMenuItem(
                id: "export",
                label: "Export as Claude plugin…",
                note: "one folder: skills, agents, hooks",
                noteBelow: true,
                help: "Its lines that are on and allowed, whether the set is on or off"
            ),
            SettingsMenuItem(
                id: "ungroup",
                label: "Ungroup",
                note: "the lines stay in the flow, back in their groups",
                noteBelow: true,
                help: set.enabled ? nil : "The set is off, so its lines stay off"
            ),
            SettingsMenuItem(
                id: "delete",
                label: "Delete set and its lines…",
                noteBelow: true,
                help: "Asks first. Their texts stay in History",
                isDanger: true
            ),
        ]
    }

    private func act(_ id: String) {
        switch id {
        case "add":
            model.openMenu = addMenu
            return
        case "rename": state.rename(set.id, in: flow.slug)
        case "export": setActions.export(set)
        case "ungroup": setActions.ungroup(set)
        case "delete": setActions.delete(set)
        default: break
        }
        model.openMenu = nil
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s10) {
            FlowField(label: "Name", hint: "Shown here and as the plugin’s name when exported.") {
                SettingsTextField(value: current.name, placeholder: "", width: nil, mono: false) { text in
                    change { $0.name = text.trimmingCharacters(in: .whitespacesAndNewlines) }
                }
            }
            FlowField(label: "About", hint: "One line for people; claude does not read it.") {
                SettingsTextField(value: current.about, placeholder: "", width: nil, mono: false) { text in
                    change { $0.about = text.trimmingCharacters(in: .whitespacesAndNewlines) }
                }
            }
            if let problem = state.problem, problem.line == FlowSetActions.problemID(set.id) {
                Text(problem.text)
                    .font(fonts.small)
                    .foregroundStyle(Theme.Color.statusError.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer(minLength: 0)
                Button {
                    state.openSet(nil, in: flow.slug)
                } label: {
                    Text("Done")
                        .font(fonts.small)
                        .foregroundStyle(Theme.Color.textBody.color)
                        .padding(.horizontal, DesignTokens.Space.s10)
                        .frame(height: FlowsSettingsMetrics.actionHeight)
                        .overlay(
                            RoundedRectangle(cornerRadius: SettingsMetrics.segmentRadius)
                                .strokeBorder(Theme.Color.borderControl.color)
                        )
                        .contentShape(Rectangle())
                }
                .settingsButtonStyle()
                .help("Closes it; changes are already saved")
            }
        }
        .padding(
            EdgeInsets(
                top: DesignTokens.Space.s4,
                leading: FlowsSettingsMetrics.rowLeading + FlowsSettingsMetrics.nestStep,
                bottom: DesignTokens.Space.s12,
                trailing: DesignTokens.Space.s10
            )
        )
    }

    private func change(_ edit: (inout FlowSet) -> Void) {
        var next = current
        edit(&next)
        guard next != current else { return }
        current = next
        setActions.save(next)
    }
}

extension FlowSetActions {
    /// The ``FlowProblem/line`` of a failed change of set `id`.
    static func problemID(_ id: String) -> String { "set/" + id }
}

/// An imported plugin as a block of SETS: its switch is the plugin's line; Allow stands next to it
/// while an update waits; expanded, its skills, agents and hooks are rows to read, without switches.
struct FlowPluginBlockView: View {
    var model: SettingsModel
    var flow: Flow
    var block: FlowPluginBlock
    var actions: FlowLineActions
    @Environment(\.settingsFonts) private var fonts

    private var state: FlowsPageState { model.flowsPage }
    private var line: FlowLine { block.line }
    private var status: FlowPluginStatus? { model.app.flows.pluginStatuses(of: flow)[line.id] }
    private var isWaiting: Bool {
        if case .waitingForAllow = status { return true }
        return false
    }
    private var isOn: Bool { line.enabled && !isWaiting }
    /// Expanded plugins share the page's expanded sets under a key no set id can be.
    private var expandKey: String { "plugin:" + line.id }
    private var isExpanded: Bool { state.isExpanded(expandKey, in: flow.slug) }
    private var menu: String { FlowBlockMenu.prefix + expandKey }
    private var isMenuOpen: Bool { model.openMenu == menu }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            head.zIndex(isMenuOpen ? 1 : 0)
            if let problem = state.problem, problem.line == line.id {
                Text(problem.text)
                    .font(fonts.small)
                    .foregroundStyle(Theme.Color.statusError.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, FlowsSettingsMetrics.rowLeading + FlowsSettingsMetrics.nestStep)
                    .padding(.bottom, DesignTokens.Space.s6)
            }
            if isExpanded, let contents = status?.plugin?.contents {
                let sections = FlowsPage.pluginSections(contents)
                if !sections.isEmpty {
                    FlowSetLines {
                        ForEach(sections) { section in
                            FlowSubgroupTitle(group: section.group)
                            ForEach(Array(section.rows.enumerated()), id: \.offset) { _, row in
                                pluginRow(row)
                            }
                        }
                    }
                }
            }
        }
    }

    private var head: some View {
        HStack(spacing: DesignTokens.Space.s12) {
            Button {
                var toggled = line
                toggled.enabled.toggle()
                actions.save(toggled)
            } label: {
                SettingsSwitchTrack(isOn: isOn, isEnabled: !isWaiting).contentShape(Rectangle())
            }
            .settingsButtonStyle(enabled: !isWaiting)
            .disabled(isWaiting)
            .frame(width: FlowsSettingsMetrics.switchColumn)
            .help(
                isWaiting
                    ? "Allow it first: the update runs something new"
                    : isOn ? "Turn off; claude stops loading it" : "Turn on"
            )
            .accessibilityLabel(line.title)
            .accessibilityAddTraits(.isToggle)
            .accessibilityValue(isOn ? "on" : "off")
            HStack(spacing: DesignTokens.Space.s8) {
                FlowChevron(isExpanded: isExpanded) { state.toggleExpanded(expandKey, in: flow.slug) }
                Button {
                    model.openMenu = nil
                    state.toggleExpanded(expandKey, in: flow.slug)
                } label: {
                    HStack(spacing: DesignTokens.Space.s8) {
                        Text(status?.plugin?.contents.name ?? line.title)
                            .font(fonts.body)
                            .fontWeight(.semibold)
                            .foregroundStyle((isOn ? Theme.Color.textPrimary : Theme.Color.textMuted).color)
                            .lineLimit(1)
                        FlowPluginTag(text: FlowsPage.pluginTag(status))
                            .help(sourceText ?? "")
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: FlowsSettingsMetrics.setRowMinHeight)
                    .contentShape(Rectangle())
                }
                .settingsButtonStyle()
                .help(isExpanded ? "Hide what it holds" : "What it holds")
            }
            HStack(spacing: DesignTokens.Space.s10) {
                Text(status.map(FlowsPage.pluginSummary) ?? "")
                    .foregroundStyle(summaryColor.color)
                    .lineLimit(1)
                    // The row's height, so the tooltip is not only on the short line of text.
                    .frame(minHeight: FlowsSettingsMetrics.setRowMinHeight)
                    .contentShape(Rectangle())
                    .help(status.flatMap(FlowsPage.pluginProblem) ?? "")
                if isWaiting {
                    Text(status.map(FlowsPage.pluginDetail) ?? "")
                        .foregroundStyle(Theme.Color.statusWaiting.color)
                        .lineLimit(1)
                    SettingsLink(title: "Allow") { actions.allow(line) }
                        .help("Shows what it runs first; then claude loads it in every project with this flow")
                        .fixedSize()
                }
                FlowMoreButton(isOpen: isMenuOpen, owner: status?.plugin?.contents.name ?? line.title) {
                    model.openMenu = isMenuOpen ? nil : menu
                }
                .help(isGit ? "Update or remove it" : "Remove it")
                .settingsMenu(
                    isOpen: isMenuOpen,
                    alignment: .topTrailing,
                    below: FlowsSettingsMetrics.moreSize.height
                ) {
                    SettingsMenu(items: menuItems, width: FlowsSettingsMetrics.setMenuWidth, pick: act)
                }
            }
            .font(fonts.small)
        }
        .padding(.horizontal, FlowsSettingsMetrics.rowLeading)
        .padding(.vertical, DesignTokens.Space.s2)
    }

    private var summaryColor: RGBA {
        switch status {
        case .clash, .notLoaded: Theme.Color.statusError
        default: Theme.Color.textMuted
        }
    }

    private var isGit: Bool {
        if case .git = status?.source { return true }
        return false
    }

    private var sourceText: String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        return status?.source?.text(home: String(home.dropLast(home.hasSuffix("/") ? 1 : 0)))
    }

    private var menuItems: [SettingsMenuItem] {
        var items: [SettingsMenuItem] = []
        if isGit {
            items.append(
                SettingsMenuItem(id: "update", label: "Update", note: "pulls it again from git", noteBelow: true)
            )
        }
        items.append(
            SettingsMenuItem(
                id: "remove",
                label: "Remove",
                note: "its copy goes too when no flow loads it",
                noteBelow: true,
                isDanger: true
            )
        )
        return items
    }

    private func act(_ id: String) {
        model.openMenu = nil
        switch id {
        case "update": update()
        case "remove": actions.remove(line)
        default: break
        }
    }

    private func update() {
        guard case .plugin(let slug) = line.kind else { return }
        let id = line.id
        Task { [state, flows = model.app.flows] in
            do {
                try await flows.updatePlugin(slug)
                if state.problem?.line == id { state.problem = nil }
            } catch {
                state.problem = FlowProblem(
                    line: id,
                    text: "Couldn’t update: " + FlowsPage.importProblem(error, action: "update")
                )
            }
        }
    }

    private func pluginRow(_ row: FlowPluginRow) -> some View {
        HStack(spacing: DesignTokens.Space.s12) {
            // No switch: the plugin loads whole.
            Color.clear.frame(width: FlowsSettingsMetrics.switchColumn, height: 1)
            Text(row.title)
                .font(fonts.body)
                .foregroundStyle((isOn ? Theme.Color.textPrimary : Theme.Color.textMuted).color)
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: FlowsSettingsMetrics.rowMinHeight, alignment: .leading)
            Text(row.detail)
                .font(fonts.small)
                .foregroundStyle(Theme.Color.textMuted.color)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(row.detail)
        }
        .padding(.leading, FlowsSettingsMetrics.rowLeading(inSet: true))
        .padding(.trailing, FlowsSettingsMetrics.rowLeading)
        .padding(.vertical, DesignTokens.Space.s2)
    }
}

/// Menu ids of the blocks of SETS: `flows.block.<set>` and `….add` for its + Add to.
enum FlowBlockMenu {
    static let prefix = "flows.block."
    static let addSuffix = ".add"
}

/// The lines of an expanded set or plugin: indented, right of a dashed line.
struct FlowSetLines<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        // An open line's background keeps off the dashed line.
        .padding(.leading, FlowsSettingsMetrics.setRuleGap)
        .overlay(alignment: .leading) {
            FlowVerticalLine()
                .stroke(
                    Theme.Color.borderControl.color,
                    style: StrokeStyle(lineWidth: 1, dash: FlowsSettingsMetrics.emptyDash)
                )
                .frame(width: 1)
        }
        // The line ends with the last line, not at the card's edge (board: `margin-bottom: 6px`).
        .padding(.bottom, DesignTokens.Space.s6)
        .padding(.leading, FlowsSettingsMetrics.setIndent)
    }
}

/// The small caps name of a group inside a set: `WHEN YOU SEND A MESSAGE`.
struct FlowSubgroupTitle: View {
    var group: FlowGroup
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        Text(group.title)
            .font(fonts.font(DesignTokens.Text.labelCaps, size: FlowsSettingsMetrics.subgroupSize))
            .tracking(FlowsSettingsMetrics.subgroupSize * DesignTokens.Text.labelCaps.tracking)
            .foregroundStyle(Theme.Color.textFaint.color)
            .padding(FlowsSettingsMetrics.subgroupInsets)
    }
}

/// `plugin · git` after a plugin block's name.
private struct FlowPluginTag: View {
    var text: String
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        Text(text)
            .font(fonts.font(DesignTokens.Text.monoTiny))
            .foregroundStyle(Theme.Color.textMuted.color)
            .padding(FlowsSettingsMetrics.tagInsets)
            .overlay(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.xs).strokeBorder(Theme.Color.borderControl.color)
            )
            .fixedSize()
    }
}

/// ▸ or ▾ before a set's or plugin's name.
private struct FlowChevron: View {
    var isExpanded: Bool
    var toggle: () -> Void

    var body: some View {
        let icon = isExpanded ? Icon.chevronDown : Icon.chevronRight
        Button(action: toggle) {
            SettingsIcon(data: icon.pathData)
                .icon(
                    size: FlowsSettingsMetrics.chevron,
                    color: Theme.Color.textMuted.color,
                    lineWidth: icon.strokeWidth
                )
                .contentShape(Rectangle())
        }
        .settingsButtonStyle()
        .help(isExpanded ? "Hide its lines" : "Show its lines")
        .accessibilityLabel(isExpanded ? "Collapse" : "Expand")
    }
}

/// The ⋯ of a set or plugin row.
struct FlowMoreButton: View {
    var isOpen: Bool
    /// The name of the set or plugin, for VoiceOver: the button shows only the icon.
    var owner: String
    var toggle: () -> Void

    /// What VoiceOver calls the button.
    static func label(of owner: String) -> String {
        "More for \(owner)"
    }

    var body: some View {
        Button(action: toggle) {
            SettingsIcon(data: Icon.more.pathData)
                .icon(
                    size: FlowsSettingsMetrics.moreIcon,
                    color: Theme.Color.textBody.color,
                    lineWidth: Icon.more.strokeWidth
                )
                .frame(width: FlowsSettingsMetrics.moreSize.width, height: FlowsSettingsMetrics.moreSize.height)
                .background(
                    RoundedRectangle(cornerRadius: SettingsMetrics.segmentRadius)
                        .fill(isOpen ? Theme.Color.surfaceSelected.color : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: SettingsMetrics.segmentRadius)
                        .strokeBorder(Theme.Color.borderControl.color)
                )
                .contentShape(Rectangle())
        }
        .settingsButtonStyle()
        .accessibilityLabel(Self.label(of: owner))
    }
}

private struct FlowVerticalLine: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        return path
    }
}

/// A row with its identity: a new line keeps its row once saved, so the field being typed in keeps focus.
struct FlowKeyedRow {
    var key: String
    var row: FlowRow

    init(row: FlowRow, flow: String, state: FlowsPageState) {
        self.row = row
        if let draft = state.draft, draft.flow == flow, draft.line.id == row.line.id {
            key = FlowsPage.draftID
        } else {
            key = row.id
        }
    }
}
