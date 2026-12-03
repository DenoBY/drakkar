import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// The Settings window's content: the page list with search, and the page.
struct SettingsRootView: View {
    @Bindable var model: SettingsModel
    @FocusState private var searchFocused: Bool

    var body: some View {
        HStack(spacing: 0) {
            nav
            Theme.Color.borderDivider.color.frame(width: 1)
            Group {
                if model.page == .flows {
                    // Flows lays out its own head, tree and editor down to the window's bottom.
                    SettingsFlowsPage(model: model)
                        .onAppear { model.checkAgents() }
                } else if model.page == .automations {
                    // Automations has the same frame as Flows: its head, its tree, what is selected in it.
                    SettingsAutomationsPage(model: model)
                } else if model.page == .connections {
                    SettingsConnectionsPage(model: model)
                } else if model.page == .machines {
                    SettingsMachinesPage(model: model)
                } else if model.page == .proxy {
                    SettingsProxyPage(model: model)
                } else {
                    ScrollViewReader { scroller in
                        ScrollView {
                            SettingsPageView(model: model)
                                .padding(SettingsMetrics.pageInsets)
                                .frame(maxWidth: SettingsMetrics.pageWidth, alignment: .leading)
                                .frame(maxWidth: .infinity)
                                .chromeScrollers()
                        }
                        // The first match of the page comes into view as the query or the page changes.
                        .onChange(of: model.firstMatchOnPage) { _, id in
                            guard let id else { return }
                            withAnimation(.easeOut(duration: 0.15)) { scroller.scrollTo(id, anchor: .center) }
                        }
                        .onAppear {
                            if let id = model.firstMatchOnPage { scroller.scrollTo(id, anchor: .center) }
                        }
                    }
                }
            }
            .background(Theme.Color.surfaceChrome.color)
            .onTapGesture { model.openMenu = nil }
            .closesOnEscape(when: model.openMenu != nil) { model.openMenu = nil }
        }
        .environment(
            \.settingsFonts,
            SettingsFonts(fontSize: model.settings.interfaceFontSize)
        )
        .background(
            Button("") { searchFocused = true }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(model.isDialogShown)
                .hidden()
        )
    }

    private var nav: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s2) {
            SettingsSearchField(
                text: $model.query,
                placeholder: "Search settings",
                shortcut: "⌘F",
                focus: $searchFocused
            )
            .disabled(model.isDialogShown)
            .padding(.bottom, DesignTokens.Space.s8)
            ForEach(model.visibleGroups, id: \.self) { group in
                if group != model.visibleGroups.first {
                    // The gap between groups is 12 with the list's own gap on each side; no line, no title.
                    Color.clear.frame(height: DesignTokens.Space.s12 - 2 * DesignTokens.Space.s2)
                }
                ForEach(group) { page in
                    NavItem(page: page, isCurrent: page == model.page, count: model.matchCount(on: page)) {
                        model.show(page)
                    }
                }
            }
            if model.hasNoMatch {
                NoMatchNote(query: model.query)
            }
            Spacer(minLength: 0)
        }
        .padding(Metrics.sidebarPadding)
        .frame(width: SettingsMetrics.navWidth - 1)
        .frame(maxHeight: .infinity)
        .background(Theme.Color.surfaceSidebar.color)
    }
}

private struct NavItem: View {
    var page: SettingsPage
    var isCurrent: Bool
    var count: Int?
    var pick: () -> Void
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        Button(action: pick) {
            HStack(spacing: DesignTokens.Space.s10) {
                SettingsIcon(data: page.icon).icon(size: SettingsMetrics.navIcon, color: foreground)
                Text(page.title).font(fonts.body).foregroundStyle(foreground)
                Spacer(minLength: 0)
                if let count {
                    Text("\(count)")
                        .font(fonts.monoSmall)
                        .foregroundStyle((isCurrent ? Theme.Color.textBody : Theme.Color.textMuted).color)
                }
            }
            .padding(.horizontal, SettingsMetrics.navItemPadding)
            .frame(height: SettingsMetrics.navItemHeight)
            .background(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                    .fill(isCurrent ? Theme.Color.surfaceSelected.color : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .settingsButtonStyle()
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    private var foreground: Color {
        (isCurrent ? Theme.Color.textPrimary : Theme.Color.textBody).color
    }
}

/// In place of the page list when the search finds nothing.
private struct NoMatchNote: View {
    var query: String
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s4) {
            Text("No settings match “\(query.trimmingCharacters(in: .whitespaces))”.")
                .foregroundStyle(Theme.Color.textBody.color)
            Text("Esc clears the search.").foregroundStyle(Theme.Color.textMuted.color)
        }
        .font(fonts.small)
        .padding(.horizontal, SettingsMetrics.navItemPadding)
    }
}

/// A caps heading and its rows.
struct SettingsGroup<Content: View>: View {
    var title: String?
    /// Between the heading and the rows: 12 on most pages, 6 over the lines of a flow.
    var spacing: CGFloat = DesignTokens.Space.s12
    @ViewBuilder var content: Content
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            if let title {
                Text(title)
                    .font(fonts.caps)
                    .tracking(DesignTokens.Text.labelCaps.kern)
                    .foregroundStyle(Theme.Color.textMuted.color)
            }
            content
        }
    }
}

/// A label on the left, the control and its hint on the right.
private struct SettingsRow<Control: View>: View {
    var key: SettingsKey
    /// The label in place of the catalog's, such as the agent's name on a row of each agent.
    var label: String?
    var mark: AgentKind?
    var hint: String?
    var hintIndent: CGFloat = 0
    var highlighted: Bool
    var control: Control
    @Environment(\.settingsFonts) private var fonts

    init(
        _ key: SettingsKey,
        label: String? = nil,
        mark: AgentKind? = nil,
        hint: String? = nil,
        hintIndent: CGFloat = 0,
        highlighted: Bool,
        @ViewBuilder control: () -> Control
    ) {
        self.key = key
        self.label = label
        self.mark = mark
        self.hint = hint
        self.hintIndent = hintIndent
        self.highlighted = highlighted
        self.control = control()
    }

    var body: some View {
        HStack(alignment: .top, spacing: DesignTokens.Space.s16) {
            HStack(spacing: DesignTokens.Space.s6) {
                if let mark { Text.agentMark(mark, font: fonts.nsFont(DesignTokens.Text.body)) }
                Text(label ?? key.entry.label)
                    .foregroundStyle(Theme.Color.textBody.color)
                    .background(highlighted ? Theme.Color.searchMatch.color : Color.clear)
            }
            .font(fonts.body)
            .padding(.top, SettingsMetrics.labelTop)
            .frame(width: SettingsMetrics.labelWidth, alignment: .leading)
            VStack(alignment: .leading, spacing: DesignTokens.Space.s6) {
                // An open dropdown covers the hint under it.
                control.zIndex(1)
                if let hint {
                    Text(hint)
                        .font(fonts.small)
                        .foregroundStyle(Theme.Color.textMuted.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: SettingsMetrics.hintWidth, alignment: .leading)
                        .padding(.leading, hintIndent)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .id(key.rawValue)
    }
}

/// The page shown on the right.
struct SettingsPageView: View {
    @Bindable var model: SettingsModel
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s24) {
            VStack(alignment: .leading, spacing: DesignTokens.Space.s4) {
                Text(model.page.title).font(fonts.title).foregroundStyle(Theme.Color.textPrimary.color)
                if let lead {
                    Text(lead)
                        .font(fonts.small)
                        .foregroundStyle(Theme.Color.textMuted.color)
                        .frame(maxWidth: SettingsMetrics.leadWidth, alignment: .leading)
                }
                if model.page == .notifications, model.app.notificationPermission == .denied {
                    notificationsDenied
                }
            }
            switch model.page {
            case .general: general
            case .appearance: appearance
            case .terminal: terminal
            case .agents: agents
            case .scratch: scratch
            case .notifications: NotificationsPage(model: model)
            case .flows, .automations, .connections, .machines, .proxy: EmptyView()
            case .git: git
            case .files: FilesPage(model: model)
            case .languages: LanguagesPage(model: model)
            case .keymap: KeymapPage(model: model)
            }
        }
        .onAppear { model.checkAgents() }
    }

    private var settings: DrakkarCore.Settings { model.settings }

    /// The hint under Reopen projects and tabs: how an agent tab comes back, with the default agent's resume
    /// command.
    private var reopenHint: String {
        let agent = AgentKind.defaultAgent
        let resume = model.app.agents[agent]?.program.map { " (\($0.resumeCommand))" } ?? ""
        return "Tabs come back with their splits and folders; a \(agent.name) tab resumes its own session\(resume)."
    }

    private var lead: String? {
        switch model.page {
        case .agents:
            "Programs Drakkar starts in workspaces. Paths are found in your login shell PATH; choose another to override."
        case .scratch:
            "A \(AgentKind.defaultAgent.name) you can ask from anywhere, away from your projects. It can change your "
                + "automations, connections, flows and any project's backlog, but no workspaces. The folder applies to "
                + "new sessions; the permission mode, to resumed ones too."
        case .notifications:
            "In window: the stack at the bottom right. macOS: a banner while Drakkar is in the background. The sound "
                + "plays with either. Everything also stays in the history under the bell in the title bar until you quit."
        case .files:
            "Folders the Files tree, Open file and Find in files leave out — in every project or in one."
        case .languages:
            "Completion, go to definition and errors in the editor come from language servers. Drakkar looks for each on "
                + "your login shell PATH, then in the Homebrew, npm, cargo and go folders, and never installs one by itself."
        default:
            nil
        }
    }

    /// The line under the lead of Notifications while macOS shows none of Drakkar's banners, with the way to turn
    /// them on.
    private var notificationsDenied: some View {
        HStack(spacing: DesignTokens.Space.s6) {
            Text("macOS notifications are off for Drakkar.")
                .font(fonts.small)
                .foregroundStyle(Theme.Color.statusWaiting.color)
            SettingsLink(title: "Open System Settings", hovers: true) {
                if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
    }

    private func lit(_ key: SettingsKey) -> Bool { model.isHighlighted(key) }

    private func switchRow(
        _ key: SettingsKey,
        text: String,
        hint: String? = nil,
        value: Bool,
        set: @escaping (inout DrakkarCore.Settings, Bool) -> Void
    ) -> some View {
        SettingsRow(key, hint: hint, hintIndent: SettingsMetrics.switchHintIndent, highlighted: lit(key)) {
            // A row without a label shows the match on its sentence.
            SettingsSwitch(text: text, isOn: value, highlighted: lit(key) && key.entry.label.isEmpty) {
                model.update { set(&$0, !value) }
            }
        }
    }

    private func menuBinding(_ id: String) -> Binding<Bool> {
        Binding(get: { model.openMenu == id }, set: { model.openMenu = $0 ? id : nil })
    }

    // MARK: - General

    private var general: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s24) {
            SettingsGroup(title: "STARTUP") {
                SettingsRow(
                    .start,
                    hint: settings.onStart == .reopen
                        ? reopenHint
                        : "Each project still opens with the tabs it had when you closed it.",
                    highlighted: lit(.start)
                ) {
                    SettingsSegmented(
                        options: [
                            SettingsSegment(
                                id: DrakkarCore.Settings.StartBehavior.reopen.rawValue,
                                label: "Reopen projects and tabs"
                            ),
                            SettingsSegment(
                                id: DrakkarCore.Settings.StartBehavior.welcome.rawValue,
                                label: "Show Welcome"
                            ),
                        ],
                        selected: settings.onStart.rawValue
                    ) { id in model.update { $0.onStart = DrakkarCore.Settings.StartBehavior(rawValue: id) ?? .reopen }
                    }
                }
            }
            SettingsGroup(title: "CLOSING") {
                switchRow(
                    .quit,
                    text: "Ask before quitting while agents are working",
                    hint: "Lists the live agents. They stop when Drakkar quits.",
                    value: settings.askBeforeQuitWhileWorking
                ) { $0.askBeforeQuitWhileWorking = $1 }
                switchRow(
                    .pane,
                    text: "Ask before closing a pane or tab with a running program",
                    hint:
                        "Names the program. \(Keymap.keys(ofCommand: "closep", in: settings.keymap) ?? "Close pane"), "
                        + "the tab’s ×, Close tab and Close other tabs ask; "
                        + "a pane at the shell prompt closes without asking.",
                    value: settings.askBeforeClosingRunningPane
                ) { $0.askBeforeClosingRunningPane = $1 }
                switchRow(
                    .tab,
                    text: "Ask before closing a tab with a working agent",
                    hint:
                        "Keep running in the background, Stop, or Cancel. "
                        + "Off: the tab closes and its agent keeps running.",
                    value: settings.askBeforeClosingWorkingAgent
                ) { $0.askBeforeClosingWorkingAgent = $1 }
            }
            SettingsGroup(title: "SLEEP") {
                // The switch counts only this Mac's work; the line under it tells why the Mac is kept awake now.
                SettingsRow(.sleep, highlighted: lit(.sleep)) {
                    VStack(alignment: .leading, spacing: DesignTokens.Space.s6) {
                        SettingsSwitch(
                            text: "Keep this Mac awake while its agents work",
                            isOn: settings.keepAwakeWhileWorking
                        ) {
                            let enable = !settings.keepAwakeWhileWorking
                            model.update { $0.keepAwakeWhileWorking = enable }
                        }
                        Group {
                            Text((model.awake ?? AwakeNow(holding: false, agents: 0)).hint).font(fonts.small)
                                .foregroundStyle(Theme.Color.textMuted.color)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: SettingsMetrics.hintWidth, alignment: .leading)
                            // Why it keeps the Mac awake now, only while it may, once this Mac's host told.
                            if settings.keepAwakeWhileWorking, let awake = model.awake { AwakeLine(awake: awake) }
                        }
                        .padding(.leading, SettingsMetrics.switchHintIndent)
                    }
                }
            }
            SettingsGroup(title: "UPDATES") {
                SettingsRow(.updates, highlighted: lit(.updates)) {
                    // The updater follows the setting by itself; a build from source has no updater.
                    SettingsSwitch(
                        text: "Check for updates automatically",
                        isOn: settings.checkForUpdates,
                        isEnabled: !model.updates.isLocalBuild
                    ) {
                        let enable = !settings.checkForUpdates
                        model.update { $0.checkForUpdates = enable }
                    }
                    UpdateStatus(updates: model.updates).padding(.leading, SettingsMetrics.switchHintIndent)
                }
            }
        }
    }

    // MARK: - Appearance

    private var appearance: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s24) {
            SettingsGroup(title: "THEME") {
                SettingsRow(
                    .theme,
                    hint: "Darcula is the only theme for now. It colours the interface and the terminal.",
                    highlighted: lit(.theme)
                ) {
                    SettingsSelect(
                        options: [SettingsOption(id: "darcula", label: "Darcula", note: "dark")],
                        selected: "darcula",
                        footnote: "More themes later",
                        isOpen: menuBinding("theme")
                    ) { _ in }
                }
                .zIndex(model.openMenu == "theme" ? 1 : 0)
            }
            .zIndex(model.openMenu == "theme" ? 1 : 0)
            SettingsGroup(title: "FONTS") {
                SettingsRow(
                    .uiSize,
                    hint: "Applies to the whole window after Drakkar restarts.",
                    highlighted: lit(.uiSize)
                ) {
                    SettingsStepper(value: settings.interfaceFontSize, range: SettingsMetrics.interfaceSizes) { size in
                        model.update { $0.interfaceFontSize = size }
                    }
                }
                SettingsRow(.font, hint: "Monospaced fonts on this Mac.", highlighted: lit(.font)) {
                    SettingsSelect(
                        options: model.monospacedFonts.map {
                            SettingsOption(id: $0, label: $0, note: $0 == DesignTokens.Font.mono ? "bundled" : nil)
                        },
                        selected: settings.terminalFont,
                        isOpen: menuBinding("font")
                    ) { font in model.update { $0.terminalFont = font } }
                }
                .zIndex(model.openMenu == "font" ? 1 : 0)
                SettingsRow(
                    .termSize,
                    hint: "⌘+ and ⌘- change one pane for now; ⌘0 brings it back to this size.",
                    highlighted: lit(.termSize)
                ) {
                    SettingsStepper(value: settings.terminalFontSize, range: SettingsMetrics.terminalSizes) { size in
                        model.update { $0.terminalFontSize = size }
                    }
                }
                SettingsRow(.preview, highlighted: lit(.preview)) {
                    TerminalPreview(family: settings.terminalFont, size: settings.terminalFontSize)
                }
            }
            .zIndex(model.openMenu == "font" ? 1 : 0)
        }
    }

    // MARK: - Terminal

    private var terminal: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s12) {
            SettingsRow(
                .shell,
                hint: "For new tabs and panes. Agents start inside it.",
                highlighted: lit(.shell)
            ) {
                SettingsSelect(
                    options: [SettingsOption(id: "", label: "Login shell", note: model.loginShell)]
                        + model.shells.map { SettingsOption(id: $0, label: $0) },
                    selected: settings.shell ?? "",
                    isOpen: menuBinding("shell")
                ) { shell in model.update { $0.shell = shell.isEmpty ? nil : shell } }
            }
            .zIndex(model.openMenu == "shell" ? 1 : 0)
            SettingsRow(.scrollback, hint: "Older lines are dropped.", highlighted: lit(.scrollback)) {
                HStack(spacing: DesignTokens.Space.s8) {
                    SettingsTextField(
                        value: "\(settings.scrollbackLines)",
                        placeholder: "",
                        width: SettingsMetrics.scrollbackWidth
                    ) { text in
                        guard let lines = Int(text.trimmingCharacters(in: .whitespaces)), lines >= 0 else { return }
                        model.update { $0.scrollbackLines = lines }
                    }
                    Text("lines per pane").font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
                }
            }
            SettingsRow(
                .cursor,
                hint: "Programs such as \(AgentKind.defaultAgent.name) or vim get a block. "
                    + "Block and Underline apply everywhere.",
                highlighted: lit(.cursor)
            ) {
                SettingsSegmented(
                    options: [
                        SettingsSegment(id: "bar", label: "Bar"), SettingsSegment(id: "block", label: "Block"),
                        SettingsSegment(id: "underline", label: "Underline"),
                    ],
                    selected: settings.cursor.rawValue
                ) { id in model.update { $0.cursor = DrakkarCore.Settings.CursorStyle(rawValue: id) ?? .block } }
            }
            SettingsRow(.option, hint: optionHint, highlighted: lit(.option)) {
                SettingsSegmented(
                    options: [
                        SettingsSegment(id: DrakkarCore.Settings.OptionKey.symbols.rawValue, label: "Types symbols"),
                        SettingsSegment(id: DrakkarCore.Settings.OptionKey.leftMeta.rawValue, label: "Left ⌥ is Meta"),
                        SettingsSegment(id: DrakkarCore.Settings.OptionKey.bothMeta.rawValue, label: "Both are Meta"),
                    ],
                    selected: settings.optionKey.rawValue
                ) { id in model.update { $0.optionKey = DrakkarCore.Settings.OptionKey(rawValue: id) ?? .symbols } }
            }
            switchRow(
                .copy,
                text: "Copy selected text to the clipboard",
                value: settings.copyOnSelect
            ) {
                $0.copyOnSelect = $1
            }
        }
    }

    private var optionHint: String {
        switch settings.optionKey {
        case .symbols: "⌥ types @, € and other symbols, as in every Mac app. Word jumps in the shell need Esc instead."
        case .leftMeta: "Left ⌥ sends Meta for word jumps (⌥←) and Emacs keys; right ⌥ still types @, €."
        case .bothMeta: "Both ⌥ keys send Meta. Symbols like @ and € can no longer be typed with ⌥."
        }
    }

    // MARK: - Agents

    private var agents: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s24) {
            SettingsGroup(title: "PROGRAMS") {
                ForEach(AgentKind.agents, id: \.self) { agent in
                    SettingsRow(
                        .agentPath,
                        label: agent.name,
                        mark: agent,
                        highlighted: lit(.agentPath)
                    ) {
                        AgentPathField(model: model, agent: agent)
                    }
                }
            }
            SettingsGroup(title: "STATUS BAR") {
                SettingsRow(.statusBarShow, hint: "For the agent pane in focus.", highlighted: lit(.statusBarShow)) {
                    StatusBarShowControl(model: model)
                }
            }
        }
    }

    // MARK: - Scratch

    private var scratch: some View {
        SettingsGroup {
            SettingsRow(.scratchFolder, hint: scratchFolderHint, highlighted: lit(.scratchFolder)) {
                ScratchFolderControl(model: model)
            }
            SettingsRow(.scratchMode, highlighted: lit(.scratchMode)) {
                ScratchModeControl(model: model, isOpen: menuBinding(SettingsKey.scratchMode.rawValue))
            }
        }
    }

    /// The hint under Folder, with the files the default agent reads in a folder.
    private var scratchFolderHint: String {
        let agent = AgentKind.defaultAgent
        let rules = model.app.agents[agent]?.program.map { ": its \($0.folderRules)" } ?? ""
        return "\(agent.name) starts here. Add rules and skills to this folder\(rules). New sessions use it; earlier "
            + "ones keep their folder."
    }

    // MARK: - Workspaces & Git

    private var git: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s24) {
            SettingsGroup(title: "WORKSPACES") {
                SettingsRow(
                    .worktrees,
                    hint: "Each project gets its own folder there: backend → "
                        + "\(locationExample)/backend-1a2b3c4d/ws-4. Outside the project, so git status, Files "
                        + "and Open file stay clean; Spotlight and Time Machine skip it. Existing .worktrees stay where "
                        + "they are and keep working until deleted.",
                    highlighted: lit(.worktrees)
                ) {
                    HStack(spacing: DesignTokens.Space.s8) {
                        SettingsTextField(
                            value: settings.worktreesFolder,
                            placeholder: WorktreeLocation.defaultRoot,
                            width: nil,
                            commit: saveWorktreesFolder
                        )
                        SettingsButton(title: "Choose…") { chooseWorktreesFolder() }
                        SettingsButton(title: "Reset") {
                            model.update { $0.worktreesFolder = WorktreeLocation.defaultRoot }
                        }
                    }
                    .frame(maxWidth: SettingsMetrics.locationWidth)
                }
                SettingsRow(
                    .branchTypes,
                    hint: "New workspace and the push of a ws-N branch offer type/name, such as "
                        + "\(settings.branchTypes.first ?? "feature")/login-redirect. The first is the default; "
                        + "drag to reorder. Agents get the same list, with what each type is for.",
                    highlighted: lit(.branchTypes)
                ) {
                    BranchTypesField(types: settings.branchTypes) { types in
                        model.update { $0.branchTypes = types }
                    }
                }
                switchRow(
                    .deleteBranch,
                    text: "Delete its branch when it is merged",
                    hint: "An unmerged branch stays; the confirmation offers to delete it and names the commits "
                        + "that would be lost.",
                    value: settings.deleteBranchWhenMerged
                ) { $0.deleteBranchWhenMerged = $1 }
            }
            SettingsGroup(title: "AGENT WORKSPACES") {
                switchRow(
                    .agentWorkspaces,
                    text: "Agents can create workspaces",
                    hint: settings.agentsCanCreateWorkspaces
                        ? "Agents split a task into workspaces and see how they are doing; branch types above are "
                            + "offered to them. They merge or delete a workspace only when you ask, and never push."
                        : "Off: agents can't create workspaces, and automations can't start tasks. Their other Drakkar "
                            + "tools stay, and so do workspaces already made.",
                    value: settings.agentsCanCreateWorkspaces
                ) { $0.agentsCanCreateWorkspaces = $1 }
            }
            SettingsGroup(title: "GIT") {
                switchRow(
                    .fetch,
                    text: "Fetch from remotes every \(fetchMinutes) minutes",
                    hint: "Keeps ↑ ↓ in the branch widget current, also when a window comes to the front. "
                        + "Never pulls or merges.",
                    value: settings.fetchIntervalMinutes > 0
                ) { settings, on in settings.fetchIntervalMinutes = on ? Self.defaultFetchMinutes : 0 }
            }
            SettingsGroup(title: "REVIEW") {
                SettingsRow(
                    .review,
                    hint: settings.reviewOpenMode == .diff
                        ? "Lines with + and −, changed words highlighted."
                        : "The file as it will be after merge, changes marked in the gutter.",
                    highlighted: lit(.review)
                ) {
                    SettingsSegmented(
                        options: [
                            SettingsSegment(id: DrakkarCore.Settings.ReviewOpenMode.diff.rawValue, label: "Diff"),
                            SettingsSegment(
                                id: DrakkarCore.Settings.ReviewOpenMode.final.rawValue,
                                label: "Final code"
                            ),
                        ],
                        selected: settings.reviewOpenMode.rawValue
                    ) { id in
                        model.update { $0.reviewOpenMode = DrakkarCore.Settings.ReviewOpenMode(rawValue: id) ?? .diff }
                    }
                }
            }
        }
    }

    private static let defaultFetchMinutes = DrakkarCore.Settings().fetchIntervalMinutes

    private var fetchMinutes: Int {
        settings.fetchIntervalMinutes > 0 ? settings.fetchIntervalMinutes : Self.defaultFetchMinutes
    }

    private func saveWorktreesFolder(_ text: String) {
        let folder = text.trimmingCharacters(in: .whitespaces)
        model.update { $0.worktreesFolder = folder.isEmpty ? WorktreeLocation.defaultRoot : folder }
    }

    /// The Location as the hint shows it, `~/…` for a folder in the home folder.
    private var locationExample: String {
        (settings.worktreesFolder.trimmingCharacters(in: .whitespaces) as NSString).abbreviatingWithTildeInPath
    }

    private func chooseWorktreesFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = FinderPaths.panelStart(folderPath: settings.worktreesFolder)
        panel.message = "Choose a folder for the workspaces of every project"
        panel.prompt = "Use"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in model.update { $0.worktreesFolder = url.path(percentEncoded: false) } }
        }
    }
}

/// `Drakkar 0.1.0 · up to date` with Check now, or what the updater does with the newer version and its link.
private struct UpdateStatus: View {
    var updates: AppUpdates
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        HStack(spacing: DesignTokens.Space.s6) {
            Text(text).font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
            if let link {
                SettingsLink(title: link.title, action: link.action)
            }
        }
    }

    private var text: AttributedString {
        let current = "Drakkar \(updates.currentVersion)"
        if updates.isLocalBuild {
            // A build from source never updates itself: the user pulls and builds again.
            var command = AttributedString("git pull")
            command.font = fonts.mono
            return AttributedString(current + " (local build) · update it with ") + command
        }
        let doing: String? =
            switch updates.state {
            case .unknown: nil
            case .checking: "checking…"
            case .upToDate: "up to date"
            case .downloading(let version): "downloading \(version)…"
            case .ready(let version): "\(version) is ready"
            case .available(let version): "\(version) is available"
            case .failed: "could not check"
            }
        return AttributedString([current, doing].compactMap(\.self).joined(separator: " · "))
    }

    private var link: (title: String, action: () -> Void)? {
        guard !updates.isLocalBuild else { return nil }
        return switch updates.state {
        case .unknown, .upToDate: ("Check now", updates.check)
        case .failed: ("Try again", updates.check)
        case .ready: ("Restart…", updates.showUpdate)
        case .available: ("Install…", updates.showUpdate)
        case .checking, .downloading: nil
        }
    }
}

/// The path of an agent's program with Choose…, and whether it was found.
private struct AgentPathField: View {
    var model: SettingsModel
    var agent: AgentKind

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s6) {
            HStack(spacing: DesignTokens.Space.s8) {
                SettingsMonoLine(text: shownPath)
                SettingsButton(title: "Choose…") { choose() }
            }
            .frame(maxWidth: SettingsMetrics.pathWidth)
            status
        }
    }

    private var shownPath: String {
        programPath ?? "Not on your PATH"
    }

    /// The program chosen here, else the one found on `PATH`.
    private var programPath: String? {
        if let configured = model.settings.agentPaths[agent], !configured.isEmpty { return configured }
        if case .found(let path) = model.programs[agent] { return path }
        return nil
    }

    @ViewBuilder private var status: some View {
        switch model.programs[agent] {
        case .found:
            HStack(spacing: DesignTokens.Space.s8) {
                SettingsStatusLine(
                    dot: .done,
                    text: "Found",
                    color: Theme.Color.statusDone,
                    meta: model.settings.agentPaths[agent] == nil ? "on your login shell PATH" : "chosen here"
                )
                if model.settings.agentPaths[agent] != nil {
                    SettingsLink(title: "Use the one on PATH") { model.useAgent(agent, at: nil) }
                }
            }
        case .missing(let configured):
            HStack(spacing: DesignTokens.Space.s8) {
                SettingsStatusLine(
                    dot: .error,
                    text: configured == nil ? "Not found" : "Not found at this path",
                    color: Theme.Color.statusError
                )
                SettingsLink(title: "How to install") {
                    if let guide = agent.installGuide {
                        NSWorkspace.shared.open(guide)
                    }
                }
                if configured != nil {
                    SettingsLink(title: "Use the one on PATH") { model.useAgent(agent, at: nil) }
                }
            }
        case nil:
            SettingsStatusLine(dot: .idle, text: "Looking…", color: Theme.Color.textMuted)
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = true
        panel.directoryURL = FinderPaths.panelStart(besideFile: programPath)
        panel.message = "Choose the \(agent.name) program"
        panel.prompt = "Use"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in model.useAgent(agent, at: url.path(percentEncoded: false)) }
        }
    }
}

/// A terminal sample in the chosen font and size, in the libghostty colours.
///
/// Drawn as the terminal is, so neither its text nor its padding follows Interface font size.
private struct TerminalPreview: View {
    var family: String
    var size: Double

    private typealias Palette = DesignTokens.Color

    private var lines: [[(String, RGBA)]] {
        [
            [
                ("~/Projects/drakkar ", Palette.textMuted), ("❯ ", Palette.statusWaiting),
                (AgentKind.defaultAgent.name, Palette.termForeground),
            ],
            [
                ("\(AgentKind.defaultAgent.mark) ", Palette.accent),
                ("Editing daemon/ring_buffer.py", Palette.termForeground),
            ],
            [("  − self._buf = []", Palette.ansi1)],
            [("  + self._buf = deque(maxlen=2000)", Palette.ansi2)],
            [("14 passed", Palette.ansi2), (" in 0.82s · 0O il1 {} => !=", Palette.termForeground)],
        ]
    }

    var body: some View {
        let font = NSFont(name: family, size: size) ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        let natural = font.ascender - font.descender + font.leading
        VStack(alignment: .leading, spacing: max(0, size * SettingsMetrics.previewLineHeight - natural)) {
            ForEach(lines.indices, id: \.self) { index in
                Text(
                    lines[index].reduce(into: AttributedString()) { line, part in
                        var piece = AttributedString(part.0)
                        piece.foregroundColor = part.1.color
                        line += piece
                    }
                )
                .font(Font(font))
                .lineLimit(1)
            }
        }
        .padding(.vertical, DesignTokens.Space.Base.s10)
        .padding(.horizontal, DesignTokens.Space.Base.s12)
        .frame(maxWidth: SettingsMetrics.previewWidth, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.md).fill(Theme.Color.termBackground.color))
        .overlay(RoundedRectangle(cornerRadius: DesignTokens.Radius.md).strokeBorder(Theme.Color.borderDivider.color))
        .clipped()
    }
}
