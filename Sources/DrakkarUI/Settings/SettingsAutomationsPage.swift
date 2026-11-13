import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// Sizes of Settings › Automations that Flows does not have: the head `max-width: 500px`, the select 250 wide; skill
/// rows 22 in, the chevron's place of own files and folders 22, of a skill's 38; the table of runs; the live output
/// 196 tall.
enum AutomationsMetrics {
    static let leadWidth = Scale.length(500)
    /// The room a 12-point line needs on 18, and a 11.5-point one on 16.
    static let leadLineGap = Scale.length(3)
    static let hintLineGap = Scale.length(2)
    static let titleLinePadding = Scale.length(1)
    static let modeSelectWidth = Scale.length(250)
    static let fileRowLeading = Scale.length(22)
    static let skillRowLeading = Scale.length(22)
    static let skillFileRowLeading = Scale.length(38)
    static let groupHeight = Scale.length(26)
    static let groupInset = Scale.length(6)
    static let projectWidth = Scale.length(190)
    static let whenWidth = Scale.length(170)
    static let timeWidth = Scale.length(60)
    static let cronWidth = Scale.length(112)
    static let missedWidth = Scale.length(40)
    static let scriptWidth = Scale.length(300)
    static let secretWidth = Scale.length(150)
    static let secretListWidth = Scale.length(240)
    static let showWidth = Scale.length(240)
    static let modelWidth = Scale.length(110)
    static let tasksAtOnceWidth = Scale.length(72)
    static let tasksAtOnceListWidth = Scale.length(160)
    static let exampleWidth = Scale.length(480)
    static let runRowHeight = Scale.length(28)
    static let runHeadHeight = Scale.length(26)
    static let runWhenWidth = Scale.length(108)
    static let runStatusWidth = Scale.length(124)
    static let runTimeWidth = Scale.length(64)
    static let runTokensWidth = Scale.length(80)
    static let runCellPadding = Scale.length(10)
    static let liveHeight = Scale.length(196)
    static let liveHeadHeight = Scale.length(26)
    static let runDocWidth = Scale.length(620)
    static let toolIndent = Scale.length(40)
    static let toolHintIndent = Scale.length(62)
    static let toolRowHeight = Scale.length(21)
    static let groupRowHeight = Scale.length(23)
    static let toolNameWidth = Scale.length(170)
    static let commandChipHeight = Scale.length(18)
    static let commandChipLeading = Scale.length(6)
    static let commandChipTrailing = Scale.length(1)
    static let commandChipGap = Scale.length(1)
    static let commandRemove = Scale.length(14)
    static let commandRemoveIcon: CGFloat = 8
    static let commandRemoveRadius: CGFloat = 3
    /// Centres the first line of chips on the row's first line.
    static let commandChipsTop = (toolRowHeight - commandChipHeight) / 2
    static let commandChipsRowGap = Scale.length(3)
    /// The gap after `Only:`, beside the chips' own.
    static let commandOnlyGap = Scale.length(2)
    static let emptyTextWidth = Scale.length(400)
    static let runHeadPadding = Scale.length(14)
    /// `padding: 8px 12px` of the live output, `14px 16px` of an open run, `12px 16px` of the Tools tab.
    static let liveInsets = EdgeInsets(
        top: Scale.length(8),
        leading: Scale.length(12),
        bottom: Scale.length(8),
        trailing: Scale.length(12)
    )
    static let runDocInsets = EdgeInsets(
        top: Scale.length(14),
        leading: Scale.length(16),
        bottom: Scale.length(14),
        trailing: Scale.length(16)
    )
    static let toolsInsets = EdgeInsets(
        top: Scale.length(12),
        leading: Scale.length(16),
        bottom: Scale.length(12),
        trailing: Scale.length(16)
    )
    static let startedHeadInsets = EdgeInsets(
        top: Scale.length(6),
        leading: Scale.length(10),
        bottom: Scale.length(4),
        trailing: Scale.length(10)
    )
    static let startedRowInsets = EdgeInsets(
        top: Scale.length(6),
        leading: Scale.length(10),
        bottom: Scale.length(6),
        trailing: Scale.length(10)
    )
    static let liveDot: CGFloat = 7
    static let liveHalo: CGFloat = 3
}

/// Settings › Automations: the head with `Run automations`, the tree of automations on the left, what is selected
/// on the right; it runs to the window's bottom like Flows.
struct SettingsAutomationsPage: View {
    var model: SettingsModel
    @State private var ui: AutomationsPageUI
    @State private var contextHeight: CGFloat = 0
    @Environment(\.settingsFonts) private var fonts

    init(model: SettingsModel) {
        self.model = model
        _ui = State(initialValue: AutomationsPageUI(model: model))
    }

    /// The page's coordinate space, for menus opened at the pointer.
    static let space = "automations.page"

    private var automations: AutomationsStore { model.app.automations }
    private var state: AutomationsPageState { model.automationsPage }

    var body: some View {
        VStack(spacing: 0) {
            AutomationsPageHead(model: model, ui: ui)
                .zIndex(model.openMenu == AutomationsPageState.modeMenuID ? 2 : 0)
            HStack(spacing: 0) {
                AutomationTreeView(model: model, ui: ui)
                    .frame(width: state.treeWidth)
                AutomationPane(model: model, ui: ui)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .frame(maxHeight: .infinity)
        }
        .overlay(alignment: .topLeading) { contextMenu }
        .coordinateSpace(.named(Self.space))
        .background(Theme.Color.surfaceChrome.color)
        .background(
            // ⌘D and ⌫ act on the selected skill or file, as the menus say.
            ZStack {
                Button("") { duplicateSelection() }
                    .keyboardShortcut("d", modifiers: .command)
                    .disabled(state.selection?.skill == nil)
                // The Delete key types U+007F, which SwiftUI's `.delete` (U+0008) does not match.
                Button("") { deleteSelection() }
                    .keyboardShortcut(KeyEquivalent("\u{7F}"), modifiers: [])
                    .disabled(state.selection?.skill == nil && !state.isFileRowLit)
            }
            .hidden()
        )
        .task(id: automations.entries) { await ui.reload() }
        .onChange(of: automations.runsRevision) { _, _ in Task { await ui.reload() } }
    }

    private func duplicateSelection() {
        guard case .skill(let slug, let name) = state.selection else { return }
        ui.duplicateSkill(name, in: slug)
    }

    /// ⌫ deletes ``AutomationsPageState/rowToDelete`` with Undo; typed in a field or the editor, it deletes text there.
    private func deleteSelection() {
        if let text = NSApp.keyWindow?.firstResponder as? NSText {
            text.deleteBackward(nil)
            return
        }
        guard let slug = state.selection?.slug else { return }
        let isMenuOpen = model.openMenu == AutomationsPageState.contextMenuID
        switch isMenuOpen ? state.rowToDeleteUnderMenu : state.rowToDelete {
        case .skill(let name): ui.deleteSkill(name, in: slug)
        case .file(let path): ui.deleteFile(path, in: slug)
        default: break
        }
    }

    // MARK: - Menu at the pointer

    @ViewBuilder private var contextMenu: some View {
        if let menu = state.contextMenu, model.openMenu == AutomationsPageState.contextMenuID,
            let entry = automations.entry(slug: menu.slug)
        {
            GeometryReader { page in
                let width = Self.width(of: menu.target)
                let items = Self.items(
                    of: menu.target,
                    canRunNow: automations.canRunNow(entry),
                    isRunning: entry.automation.map { !automations.runningRuns(of: $0.id).isEmpty } ?? false
                )
                SettingsMenu(items: items, width: width, leadingSlot: true) { id in
                    pick(id, menu.target, entry)
                }
                .fixedSize()
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: {
                    contextHeight = $0
                }
                .opacity(contextHeight > 0 ? 1 : 0)
                .offset(
                    SettingsFlowsPage.contextOrigin(
                        at: menu.point,
                        size: CGSize(width: width, height: contextHeight),
                        in: page.size
                    )
                )
            }
        }
    }

    private static func width(of target: AutomationContextMenu.Target) -> CGFloat {
        switch target {
        case .automation, .skill: FlowsSettingsMetrics.lineMenuWidth
        case .folder, .file, .run: FlowsSettingsMetrics.fileMenuWidth
        }
    }

    /// The items of the menu of `target`.
    ///
    /// - Parameters:
    ///   - target: What the menu is about.
    ///   - canRunNow: Whether `Run now` of an automation's menu works, as the button of its settings does.
    ///   - isRunning: The automation runs: `Stop` stands in the place of `Run now`, as on that button.
    /// - Returns: The items, top to bottom.
    static func items(
        of target: AutomationContextMenu.Target,
        canRunNow: Bool = true,
        isRunning: Bool = false
    ) -> [SettingsMenuItem] {
        let reveal = SettingsMenuItem(id: "reveal", label: "Reveal in Finder", icon: FlowIcon.reveal)
        let newFile = SettingsMenuItem(id: "newFile", label: "New file", icon: Icon.newFile.pathData)
        switch target {
        case .automation:
            return [
                isRunning
                    ? SettingsMenuItem(id: "stop", label: "Stop", icon: FlowIcon.stop)
                    : SettingsMenuItem(id: "runNow", label: "Run now", isEnabled: canRunNow, icon: FlowIcon.runNow),
                SettingsMenuItem(id: "newFile", label: "New file", startsSection: true, icon: Icon.newFile.pathData),
                SettingsMenuItem(id: "newSkill", label: "New skill", icon: FlowIcon.skill),
                SettingsMenuItem(id: "rename", label: "Rename", startsSection: true, icon: Icon.pencil.pathData),
                reveal,
                SettingsMenuItem(
                    id: "delete",
                    label: "Delete",
                    isDanger: true,
                    startsSection: true,
                    icon: Icon.trash.pathData
                ),
            ]
        case .skill:
            return [
                newFile,
                SettingsMenuItem(id: "rename", label: "Rename", startsSection: true, icon: Icon.pencil.pathData),
                SettingsMenuItem(id: "duplicate", label: "Duplicate", key: "⌘D", icon: Icon.copy.pathData),
                reveal,
                SettingsMenuItem(
                    id: "delete",
                    label: "Delete",
                    key: "⌫",
                    isDanger: true,
                    startsSection: true,
                    icon: Icon.trash.pathData
                ),
            ]
        case .folder:
            return [newFile, reveal]
        case .run:
            return [SettingsMenuItem(id: "showOutput", label: "Show output", icon: Icon.terminal.pathData)]
        case .file(let path):
            let isSkillFile = path.hasSuffix("/\(AutomationSkillFile.fileName)")
            let isFixed = AutomationsPage.isFixedFile(path)
            let note = isFixed ? (isSkillFile ? "the skill itself" : "always here") : nil
            return [
                newFile,
                SettingsMenuItem(
                    id: "rename",
                    label: "Rename",
                    note: note,
                    isEnabled: !isFixed,
                    startsSection: true,
                    icon: Icon.pencil.pathData
                ),
                reveal,
                SettingsMenuItem(
                    id: "delete",
                    label: "Delete",
                    note: note,
                    isEnabled: !isFixed,
                    isDanger: true,
                    startsSection: true,
                    icon: Icon.trash.pathData
                ),
            ]
        }
    }

    private func pick(_ id: String, _ target: AutomationContextMenu.Target, _ entry: AutomationEntry) {
        model.openMenu = nil
        state.contextMenu = nil
        switch target {
        case .automation: pickAutomation(id, entry)
        case .skill(let name): pickSkill(id, name, entry)
        case .folder(let path): pickFolder(id, path, entry)
        case .file(let path): pickFile(id, path, entry)
        case .run(let run): state.openRun = run
        }
    }

    private func pickAutomation(_ id: String, _ entry: AutomationEntry) {
        switch id {
        case "runNow": ui.runNow(entry)
        case "stop":
            if let run = entry.automation.flatMap({ automations.runningRuns(of: $0.id).first }) { ui.stop(run) }
        case "newFile": state.startNaming(in: entry.slug, skill: nil)
        case "newSkill": ui.newSkill(in: entry.slug)
        case "rename":
            state.select(slug: entry.slug)
            state.focusesName = true
        case "reveal": ui.reveal("", in: entry)
        case "delete": ui.delete(entry)
        default: break
        }
    }

    private func pickSkill(_ id: String, _ name: String, _ entry: AutomationEntry) {
        switch id {
        case "newFile": state.startNaming(in: entry.slug, skill: name)
        case "rename":
            state.select(skill: name, in: entry.slug)
            state.focusesName = true
        case "duplicate": ui.duplicateSkill(name, in: entry.slug)
        case "reveal": ui.reveal("\(AutomationsPage.skillsPrefix)\(name)", in: entry)
        case "delete": ui.deleteSkill(name, in: entry.slug)
        default: break
        }
    }

    private func pickFolder(_ id: String, _ path: String, _ entry: AutomationEntry) {
        let place = AutomationsPage.skillFile(at: path)
        switch id {
        case "newFile": state.startNaming(in: entry.slug, skill: place?.skill, folder: place?.path ?? path)
        case "reveal": ui.reveal(path, in: entry)
        default: break
        }
    }

    private func pickFile(_ id: String, _ path: String, _ entry: AutomationEntry) {
        let place = AutomationsPage.skillFile(at: path)
        let inPlace = place?.path ?? path
        switch id {
        case "newFile":
            state.startNaming(in: entry.slug, skill: place?.skill, folder: FolderTreeNode.folder(of: inPlace))
        case "rename": state.startNaming(in: entry.slug, skill: place?.skill, path: inPlace)
        case "reveal": ui.reveal(path, in: entry)
        case "delete": ui.deleteFile(path, in: entry.slug)
        default: break
        }
    }
}

/// The page's head: what the page is for, the one choice of when automations run, and why it may not work.
private struct AutomationsPageHead: View {
    var model: SettingsModel
    var ui: AutomationsPageUI
    @Environment(\.settingsFonts) private var fonts

    private var automations: AutomationsStore { model.app.automations }
    private var isOpen: Bool { model.openMenu == AutomationsPageState.modeMenuID }

    var body: some View {
        HStack(alignment: .top, spacing: DesignTokens.Space.s24) {
            VStack(alignment: .leading, spacing: DesignTokens.Space.s4) {
                Text(SettingsPage.automations.title)
                    .font(fonts.title)
                    .foregroundStyle(Theme.Color.textPrimary.color)
                    .padding(.vertical, AutomationsMetrics.titleLinePadding)
                Text(lead)
                    .font(fonts.small)
                    .lineSpacing(AutomationsMetrics.leadLineGap)
                    .padding(.vertical, AutomationsMetrics.leadLineGap / 2)
                    .foregroundStyle(Theme.Color.textMuted.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: AutomationsMetrics.leadWidth, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: DesignTokens.Space.s4) {
                modeSelect
                    .zIndex(1)
                if automations.isTurnedOffInLoginItems { turnedOff }
                if let problem = automations.jobProblem {
                    Text(problem)
                        .font(fonts.small)
                        .foregroundStyle(Theme.Color.statusError.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: AutomationsMetrics.modeSelectWidth, alignment: .trailing)
                }
            }
        }
        .padding(FlowsSettingsMetrics.headInsets)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Under the head's content: the select's menu hangs over it.
        .background(alignment: .bottom) { Theme.Color.borderDivider.color.frame(height: 1) }
    }

    private var lead: String {
        // With servers the head says where each one works.
        if model.automationMachines?.showsWhere == true {
            return "A prompt and its skills that run on a schedule and leave the result in the Inbox. Each one is a "
                + "folder on the machine where it runs. On this Mac it runs while Drakkar is closed and needs the Mac "
                + "on and you logged in; on a server it runs while this Mac is off."
        }
        let always =
            automations.mode == .always
            ? " Also runs while Drakkar is closed. Needs this Mac on and you logged in." : ""
        return "A prompt and its skills that run on a schedule and leave the result in the Inbox. "
            + "Each one is a folder you can open or copy.\(always)"
    }

    private var turnedOff: some View {
        HStack(spacing: DesignTokens.Space.s6) {
            Text("Turned off in Login Items")
                .font(fonts.small)
                .foregroundStyle(Theme.Color.statusWaiting.color)
            SettingsLink(title: "System Settings", hovers: true) {
                if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
    }

    private var modeSelect: some View {
        Button {
            ui.state.contextMenu = nil
            model.openMenu = isOpen ? nil : AutomationsPageState.modeMenuID
        } label: {
            HStack(spacing: DesignTokens.Space.s4) {
                Text("Run automations")
                    .font(fonts.field)
                    .foregroundStyle(Theme.Color.textMuted.color)
                    .lineLimit(1)
                    .fixedSize()
                Text(automations.mode.title)
                    .font(fonts.field)
                    .foregroundStyle(Theme.Color.textPrimary.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                FlowChevronDown()
            }
            .padding(.horizontal, DesignTokens.Space.s10)
            .frame(width: AutomationsMetrics.modeSelectWidth, height: DesignTokens.Size.control)
            .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).fill(selectFill.color))
            .overlay(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).strokeBorder(Theme.Color.borderControl.color)
            )
            .contentShape(Rectangle())
        }
        .settingsButtonStyle()
        .accessibilityLabel("Run automations")
        .accessibilityValue(automations.mode.title)
        .settingsMenu(isOpen: isOpen, alignment: .topTrailing, below: DesignTokens.Size.control) {
            SettingsMenu(items: modeItems, width: AutomationsMetrics.modeSelectWidth, leadingSlot: true) { id in
                model.openMenu = nil
                guard let mode = AutomationRunMode(rawValue: id), mode != automations.mode else { return }
                ui.setMode(mode)
            }
        }
        .id(SettingsKey.automationMode.rawValue)
    }

    private var selectFill: RGBA {
        if isOpen { return Theme.Color.surfaceSelected }
        return model.isHighlighted(.automationMode) ? Theme.Color.searchMatch : Theme.Color.surfaceTerminal
    }

    private var modeItems: [SettingsMenuItem] {
        AutomationRunMode.allCases.map { mode in
            SettingsMenuItem(
                id: mode.rawValue,
                label: mode.title,
                note: mode == .always ? "default" : nil,
                isCurrent: mode == automations.mode
            )
        }
    }
}

/// A status dot of the page, with the halo of a live run.
struct AutomationDot: View {
    var style: DotStyle
    var isLive = false

    var body: some View {
        Group {
            if let fill = style.fill {
                Circle().fill(fill.color)
            } else {
                Circle().strokeBorder(Theme.Color.statusIdle.color, lineWidth: Metrics.idleRingWidth)
            }
        }
        .frame(width: AutomationsMetrics.liveDot, height: AutomationsMetrics.liveDot)
        .background {
            if isLive {
                Circle()
                    .fill(DesignTokens.Color.statusWorkingHalo.color)
                    .padding(-AutomationsMetrics.liveHalo)
            }
        }
    }
}
