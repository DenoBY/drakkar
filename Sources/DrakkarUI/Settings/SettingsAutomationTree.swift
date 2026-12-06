import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// The tree on the left of Settings › Automations: groups by project, automations with a tick, their files and
/// skills, a skill's files; `+ Add` at the bottom; its right edge drags its width.
struct AutomationTreeView: View {
    var model: SettingsModel
    var ui: AutomationsPageUI
    @State private var dragStart: Double?
    @Environment(\.settingsFonts) private var fonts

    private var state: AutomationsPageState { model.automationsPage }
    private var automations: AutomationsStore { model.app.automations }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { scroller in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(groups, id: \.title) { group in
                            groupHead(group.title)
                            ForEach(group.entries, id: \.slug) { entry in
                                ForEach(state.treeRows(of: entry.slug), id: \.id) { row in
                                    rowView(row, of: entry).id(row.id)
                                }
                            }
                        }
                    }
                    .padding(FlowsSettingsMetrics.treeInsets)
                    .chromeScrollers()
                }
                .onChange(of: state.currentRow(among: rows)) { _, row in
                    if let row { scroller.scrollTo(row) }
                }
            }
            FlowFooter {
                FlowBorderedButton(highlighted: model.isHighlighted(.automationList)) {
                    model.openMenu = nil
                    ui.add()
                } label: {
                    HStack(spacing: DesignTokens.Space.s6) {
                        SettingsIcon(data: Icon.plus.pathData)
                            .icon(
                                size: FlowsSettingsMetrics.smallIcon,
                                color: Theme.Color.textBody.color,
                                lineWidth: Icon.plus.strokeWidth
                            )
                        Text("Add").font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                    }
                }
                .accessibilityLabel("Add")
                .id(SettingsKey.automationList.rawValue)
                Spacer(minLength: 0)
            }
        }
        .background(alignment: .trailing) { Theme.Color.borderDivider.color.frame(width: 1) }
        .background(Theme.Color.surfaceSidebar.color)
        .overlay(alignment: .trailing) { grip }
        .treeKeys(isActive: model.openMenu == nil && !model.isDialogShown) { state.press($0, among: rows) }
        // The row it stood on went: collapsed under another, or gone from the folder.
        .onChange(of: isFolderCursorGone, initial: true) { _, isGone in
            if isGone { state.folderCursor = nil }
        }
    }

    /// The rows of all the automations, top to bottom.
    private var rows: [AutomationTreeRow] {
        groups.flatMap { $0.entries.flatMap { state.treeRows(of: $0.slug) } }
    }

    private var isFolderCursorGone: Bool {
        guard let cursor = state.folderCursor else { return false }
        return !rows.contains { $0.id == cursor }
    }

    private var groups: [AutomationGroup] {
        let known = model.app.knownProjects
        return AutomationsPage.groups(of: automations.entries) { path in
            known.first { AutomationsPage.projectPath(of: $0.root) == path }?.name
                ?? AutomationsPage.fallbackProjectName(path)
        }
    }

    private func groupHead(_ title: String) -> some View {
        Text(title.uppercased())
            .font(fonts.caps)
            .tracking(DesignTokens.Text.labelCaps.kern)
            .foregroundStyle(Theme.Color.textMuted.color)
            .lineLimit(1)
            .padding(.horizontal, AutomationsMetrics.groupInset)
            .frame(height: AutomationsMetrics.groupHeight)
    }

    @ViewBuilder private func rowView(_ row: AutomationTreeRow, of entry: AutomationEntry) -> some View {
        switch row.item {
        case .automation:
            AutomationRow(model: model, ui: ui, entry: entry)
        case .skill(let skill):
            AutomationSkillRow(model: model, ui: ui, entry: entry, skill: skill)
        case .file, .newName:
            AutomationFileRowView(model: model, ui: ui, entry: entry, row: row)
        }
    }

    private var grip: some View {
        Color.clear
            .frame(width: FlowsSettingsMetrics.grip)
            .contentShape(Rectangle())
            .offset(x: FlowsSettingsMetrics.grip / 2)
            .pointerStyle(.columnResize)
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { drag in
                        let start = dragStart ?? state.treeWidth
                        dragStart = start
                        state.resizeTree(to: start + drag.translation.width)
                    }
                    .onEnded { _ in dragStart = nil }
            )
            .accessibilityHidden(true)
    }
}

/// The look shared by the rows of the tree: as tall as asked, lit while selected, a click selects, a right click
/// opens the menu at the pointer.
private struct AutomationTreeRowFrame<Content: View>: View {
    var model: SettingsModel
    var ui: AutomationsPageUI
    var slug: String
    var name: String
    var height: CGFloat
    var leading: CGFloat
    var isSelected: Bool
    var menuTarget: AutomationContextMenu.Target
    /// What selects the row as its menu opens; `nil` keeps what shows, as a folder's click would only collapse it.
    var selectForMenu: (() -> Void)?
    var select: () -> Void
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 0) { content }
            .padding(.leading, leading)
            .padding(.trailing, FlowsSettingsMetrics.rowTrailing)
            .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                    .fill(isSelected ? Theme.Color.surfaceSelected.color : Color.clear)
            )
            .contentShape(Rectangle())
            .pointerStyle(.link)
            .onTapGesture(perform: click)
            .overlay {
                GeometryReader { geometry in
                    FlowRowMenuArea(label: "Menu for \(name)") { point in
                        let origin = geometry.frame(in: .named(SettingsAutomationsPage.space)).origin
                        // Saved now, so that a Delete from the menu keeps the typed text for its Undo.
                        ui.endEditing()
                        selectForMenu?()
                        model.automationsPage.contextMenu = AutomationContextMenu(
                            slug: slug,
                            target: menuTarget,
                            point: CGPoint(x: origin.x + point.x, y: origin.y + point.y)
                        )
                        model.openMenu = AutomationsPageState.contextMenuID
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(name)
            .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
            .accessibilityAction { click() }
    }

    /// Leaves a field or the editor, so that the arrows go to the tree.
    private func click() {
        ui.endEditing()
        model.openMenu = nil
        select()
    }
}

/// The chevron of a row that holds more.
private struct AutomationTreeChevron: View {
    var ui: AutomationsPageUI
    var isExpanded: Bool
    var height: CGFloat
    var toggle: () -> Void

    var body: some View {
        let icon = isExpanded ? Icon.chevronDown : Icon.chevronRight
        Button {
            ui.endEditing()
            toggle()
        } label: {
            SettingsIcon(data: icon.pathData)
                .icon(
                    size: FlowsSettingsMetrics.chevron,
                    color: Theme.Color.textMuted.color,
                    lineWidth: icon.strokeWidth
                )
                .frame(height: height)
                .contentShape(Rectangle())
        }
        .settingsButtonStyle()
        .accessibilityLabel(isExpanded ? "Collapse" : "Expand")
        .frame(width: FlowsSettingsMetrics.chevron)
        .padding(.trailing, FlowsSettingsMetrics.chevronGap)
    }
}

/// An automation's row: chevron, tick, its name, and what happens to it in the colour of its status.
private struct AutomationRow: View {
    var model: SettingsModel
    var ui: AutomationsPageUI
    var entry: AutomationEntry
    @Environment(\.settingsFonts) private var fonts

    private var state: AutomationsPageState { model.automationsPage }
    private var automations: AutomationsStore { model.app.automations }
    private var isSelected: Bool { state.isAutomationLit(entry.slug) }

    var body: some View {
        AutomationTreeRowFrame(
            model: model,
            ui: ui,
            slug: entry.slug,
            name: entry.displayName,
            height: FlowsSettingsMetrics.lineRowHeight,
            leading: FlowsSettingsMetrics.rowLeading,
            isSelected: isSelected,
            menuTarget: .automation,
            selectForMenu: selectForMenu
        ) {
            state.select(slug: entry.slug)
        } content: {
            AutomationTreeChevron(
                ui: ui,
                isExpanded: state.expanded.contains(entry.slug),
                height: FlowsSettingsMetrics.lineRowHeight
            ) { state.toggle(entry.slug) }
            FlowCheckbox(check: check) {
                ui.endEditing()
                ui.toggleTick(entry)
            }
            .padding(.trailing, FlowsSettingsMetrics.iconGap)
            VStack(alignment: .leading, spacing: FlowsSettingsMetrics.nameGap) {
                HStack(spacing: DesignTokens.Space.s6) {
                    Text(entry.displayName)
                        .font(fonts.field)
                        .foregroundStyle(
                            (isFaint
                                ? Theme.Color.textMuted : isSelected ? Theme.Color.textPrimary : Theme.Color.textBody)
                                .color
                        )
                        .lineLimit(1)
                        .truncationMode(.tail)
                    // The server it runs on; the name gives way first.
                    if let machine = model.automationMachines?.label(of: entry.slug) {
                        MachineTag(name: machine.name, tone: machine.health.tone).layoutPriority(1)
                    }
                }
                second
            }
        }
    }

    private func selectForMenu() {
        state.menuOpens()
    }

    private var check: FlowTreeCheck {
        switch entry.tick {
        case .on: .on
        case .off: .off
        case .waiting, .unavailable: .waiting
        }
    }

    private var rowState: AutomationRowState {
        let id = entry.automation?.id
        return AutomationsPage.rowState(
            of: entry,
            mode: automations.mode,
            running: id.flatMap { automations.runningRuns(of: $0).first },
            lastRun: id.flatMap { state.runs[$0]?.first },
            stopReason: automations.stopReason(of: entry),
            missingConnections: automations.missingConnections(of: entry)
        )
    }

    /// Its machine does not answer: the row is grey.
    private var isFaint: Bool {
        model.automationMachines.map { !$0.machine(of: entry.slug).health.isReachable } ?? false
    }

    @ViewBuilder private var second: some View {
        let shown = rowState
        if let moving = model.automationMachines?.moving[entry.slug] {
            words("moving to \(moving)…", shown)
        } else if case .offline(let since) = model.automationMachines?.machine(of: entry.slug).health {
            words("\(shown.line) · offline since \(since)", shown)
        } else if let since = shown.runningSince {
            TimelineView(.periodic(from: since, by: 1)) { timeline in
                words("\(shown.line) · \(AutomationsPage.duration(timeline.date.timeIntervalSince(since)))", shown)
            }
        } else {
            words(shown.line, shown)
        }
    }

    private func words(_ text: String, _ shown: AutomationRowState) -> some View {
        Text(text)
            .font(fonts.font(DesignTokens.Text.caption, size: FlowsSettingsMetrics.captionSize))
            .foregroundStyle((shown.tone.color ?? (isSelected ? Theme.Color.textBody : Theme.Color.textMuted)).color)
            .lineLimit(1)
            .truncationMode(.tail)
    }
}

/// A skill's row: chevron, icon, its name and what it is.
private struct AutomationSkillRow: View {
    var model: SettingsModel
    var ui: AutomationsPageUI
    var entry: AutomationEntry
    var skill: String
    @Environment(\.settingsFonts) private var fonts

    private var state: AutomationsPageState { model.automationsPage }
    private var key: String { AutomationsPageState.skillKey(entry.slug, skill) }
    private var isExpanded: Bool { state.expanded.contains(key) }
    private var isSelected: Bool { state.isSkillLit(skill, in: entry.slug) }

    var body: some View {
        AutomationTreeRowFrame(
            model: model,
            ui: ui,
            slug: entry.slug,
            name: skill,
            height: FlowsSettingsMetrics.lineRowHeight,
            leading: AutomationsMetrics.skillRowLeading,
            isSelected: isSelected,
            menuTarget: .skill(skill),
            selectForMenu: selectForMenu
        ) {
            state.select(skill: skill, in: entry.slug)
        } content: {
            AutomationTreeChevron(ui: ui, isExpanded: isExpanded, height: FlowsSettingsMetrics.lineRowHeight) {
                state.toggle(key)
            }
            SettingsIcon(data: FlowIcon.skill)
                .icon(size: FlowsSettingsMetrics.icon, color: Theme.Color.textMuted.color)
                .padding(.trailing, FlowsSettingsMetrics.iconGap)
            VStack(alignment: .leading, spacing: FlowsSettingsMetrics.nameGap) {
                Text(skill)
                    .font(fonts.field)
                    .foregroundStyle((isSelected ? Theme.Color.textPrimary : Theme.Color.textBody).color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text("the agent loads it")
                    .font(fonts.font(DesignTokens.Text.caption, size: FlowsSettingsMetrics.captionSize))
                    .foregroundStyle((isSelected ? Theme.Color.textBody : Theme.Color.textMuted).color)
                    .lineLimit(1)
            }
        }
    }

    private func selectForMenu() {
        state.menuOpens()
    }
}

/// A row of the files of an automation or of one of its skills, as the rows of the Files tree; the name of a new or
/// renamed file is typed among them.
private struct AutomationFileRowView: View {
    var model: SettingsModel
    var ui: AutomationsPageUI
    var entry: AutomationEntry
    var row: AutomationTreeRow

    private var state: AutomationsPageState { model.automationsPage }

    var body: some View {
        switch row.item {
        case .file(let file, let skill):
            if let naming = state.naming, naming.slug == entry.slug, naming.skill == skill,
                naming.path == file.node.path
            {
                nameRow(naming, skill: skill)
            } else {
                treeRow(file, skill: skill)
            }
        case .newName(let skill):
            if let naming = state.naming { nameRow(naming, skill: skill) }
        case .automation, .skill:
            EmptyView()
        }
    }

    @ViewBuilder private func treeRow(_ file: FolderTreeRow, skill: String?) -> some View {
        let path = AutomationsPage.pathInFolder(file.node.path, skill: skill)
        if file.node.isFolder {
            AutomationFolderTreeRow(
                model: model,
                ui: ui,
                slug: entry.slug,
                node: file.node,
                leading: leading(depth: file.depth, skill: skill),
                isExpanded: !state.isCollapsed(folder: path, in: entry.slug),
                isSelected: state.isLit(row),
                menuTarget: .folder(path)
            ) { state.toggle(folder: path, in: entry.slug) }
        } else {
            AutomationFileTreeRow(
                model: model,
                ui: ui,
                slug: entry.slug,
                node: file.node,
                isScript: state.files[entry.slug]?.contains { $0.path == path && AutomationsPage.isScript($0) } == true,
                note: AutomationsPage.runNote(of: path, automation: entry.automation),
                leading: leading(depth: file.depth, skill: skill),
                isSelected: state.isLit(row),
                menuTarget: .file(path)
            ) { state.move(to: row) }
        }
    }

    private func nameRow(_ naming: AutomationFileNaming, skill: String?) -> some View {
        SettingsTreeNameRow(
            name: Binding(get: { state.naming?.name ?? "" }, set: { state.typeName($0) }),
            isNew: naming.path == nil,
            problem: naming.problem,
            leading: leading(depth: naming.folder.split(separator: "/").count, skill: skill),
            give: { ui.applyNaming(naming.id) },
            cancel: { state.naming = nil }
        )
        // Opened again, the field takes the focus again.
        .id(naming.id)
    }

    private func leading(depth: Int, skill: String?) -> CGFloat {
        let base = skill == nil ? AutomationsMetrics.fileRowLeading : AutomationsMetrics.skillFileRowLeading
        return base + FilesMetrics.treeIndent * CGFloat(depth)
    }
}

/// A folder's row: chevron, its outline and its name; a click only shows or hides what it holds.
private struct AutomationFolderTreeRow: View {
    var model: SettingsModel
    var ui: AutomationsPageUI
    var slug: String
    var node: FolderTreeNode
    var leading: CGFloat
    var isExpanded: Bool
    var isSelected: Bool
    var menuTarget: AutomationContextMenu.Target
    var toggle: () -> Void
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        AutomationTreeRowFrame(
            model: model,
            ui: ui,
            slug: slug,
            name: node.path,
            height: FlowsSettingsMetrics.rowHeight,
            leading: leading,
            isSelected: isSelected,
            menuTarget: menuTarget,
            select: toggle
        ) {
            AutomationTreeChevron(
                ui: ui,
                isExpanded: isExpanded,
                height: FlowsSettingsMetrics.rowHeight,
                toggle: toggle
            )
            SettingsIcon(data: Icon.folder.pathData)
                .icon(size: FilesMetrics.treeIcon, color: Theme.Color.textMuted.color)
                .padding(.trailing, FileIcon.nameGap)
            Text(node.name)
                .font(fonts.field)
                .foregroundStyle((isSelected ? Theme.Color.textPrimary : Theme.Color.textBody).color)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(node.path)
        }
        .padding(.top, FilesMetrics.treeRowSpacing)
    }
}

/// A file's row: its icon, its name, and what the script is for at the right; the name gives way to that.
private struct AutomationFileTreeRow: View {
    var model: SettingsModel
    var ui: AutomationsPageUI
    var slug: String
    var node: FolderTreeNode
    var isScript: Bool
    var note: String?
    var leading: CGFloat
    var isSelected: Bool
    var menuTarget: AutomationContextMenu.Target
    var select: () -> Void
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        AutomationTreeRowFrame(
            model: model,
            ui: ui,
            slug: slug,
            name: node.path,
            height: FlowsSettingsMetrics.rowHeight,
            leading: leading,
            isSelected: isSelected,
            menuTarget: menuTarget,
            selectForMenu: isSelected ? nil : select,
            select: select
        ) {
            Color.clear
                .frame(width: FlowsSettingsMetrics.chevron, height: FlowsSettingsMetrics.rowHeight)
                .padding(.trailing, FlowsSettingsMetrics.chevronGap)
            FlowFileIcon(path: node.path, isExecutable: isScript, lineIcon: FilesMetrics.treeIcon)
                .padding(.trailing, FileIcon.nameGap)
            Text(node.name)
                .font(fonts.field)
                .foregroundStyle((isSelected ? Theme.Color.textPrimary : Theme.Color.textBody).color)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(node.path)
            if let note {
                Spacer(minLength: DesignTokens.Space.s8)
                Text(note)
                    .font(fonts.monoSmall)
                    .foregroundStyle((isSelected ? Theme.Color.textBody : Theme.Color.textMuted).color)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .padding(.top, FilesMetrics.treeRowSpacing)
    }
}
