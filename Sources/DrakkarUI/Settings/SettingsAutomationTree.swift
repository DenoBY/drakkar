import DrakkarCore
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
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(groups, id: \.title) { group in
                        groupHead(group.title)
                        ForEach(group.entries, id: \.slug) { entry in
                            rows(of: entry)
                        }
                    }
                }
                .padding(FlowsSettingsMetrics.treeInsets)
                .chromeScrollers()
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

    @ViewBuilder private func rows(of entry: AutomationEntry) -> some View {
        AutomationRow(model: model, ui: ui, entry: entry)
        if state.expanded.contains(entry.slug) {
            let files = state.files[entry.slug] ?? []
            AutomationFileRows(model: model, ui: ui, entry: entry, skill: nil, files: files)
            ForEach(AutomationsPage.skills(in: files), id: \.self) { skill in
                AutomationSkillRow(model: model, ui: ui, entry: entry, skill: skill)
                if state.expanded.contains(AutomationsPageState.skillKey(entry.slug, skill)) {
                    AutomationFileRows(model: model, ui: ui, entry: entry, skill: skill, files: files)
                }
            }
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
            .onTapGesture {
                model.openMenu = nil
                select()
            }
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
            .accessibilityAction {
                model.openMenu = nil
                select()
            }
    }
}

/// The chevron of a row that holds more.
private struct AutomationTreeChevron: View {
    var isExpanded: Bool
    var height: CGFloat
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
                isExpanded: state.expanded.contains(entry.slug),
                height: FlowsSettingsMetrics.lineRowHeight
            ) { state.toggle(entry.slug) }
            FlowCheckbox(check: check) { ui.toggleTick(entry) }
                .padding(.trailing, FlowsSettingsMetrics.iconGap)
            VStack(alignment: .leading, spacing: FlowsSettingsMetrics.nameGap) {
                Text(entry.displayName)
                    .font(fonts.field)
                    .foregroundStyle((isSelected ? Theme.Color.textPrimary : Theme.Color.textBody).color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                second
            }
        }
    }

    private func selectForMenu() {
        state.selectForMenu(slug: entry.slug)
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
            stopReason: automations.stopReason(of: entry)
        )
    }

    @ViewBuilder private var second: some View {
        let shown = rowState
        if let since = shown.runningSince {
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
            AutomationTreeChevron(isExpanded: isExpanded, height: FlowsSettingsMetrics.lineRowHeight) {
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
        state.selectForMenu(skill: skill, in: entry.slug)
    }
}

/// The files of an automation or of one of its skills, folders first, as the rows of the Files tree; the name of a new
/// or renamed file is typed among them.
private struct AutomationFileRows: View {
    var model: SettingsModel
    var ui: AutomationsPageUI
    var entry: AutomationEntry
    /// The skill they lie in, `nil` for the automation's own.
    var skill: String?
    /// All the files of the automation's folder.
    var files: [AutomationFileRow]

    private var state: AutomationsPageState { model.automationsPage }
    private var tree: [FolderTreeNode] {
        skill.map { AutomationsPage.skillTree($0, in: files) } ?? AutomationsPage.ownTree(in: files)
    }
    /// The name being typed here.
    private var naming: AutomationFileNaming? {
        state.naming.flatMap { $0.slug == entry.slug && $0.skill == skill ? $0 : nil }
    }

    var body: some View {
        let lit = state.litFile(in: entry.slug)
        let rows = state.shownRows(of: tree, skill: skill, in: entry.slug)
        let new = naming.flatMap { $0.path == nil ? $0 : nil }
        let place = new.map { AutomationsPage.placeOfNewName(in: $0.folder, among: rows) }
        ForEach(Array(rows.enumerated()), id: \.element.node.path) { index, row in
            if index == place, let new { nameRow(new) }
            if let naming, naming.path == row.node.path {
                nameRow(naming)
            } else {
                treeRow(row, lit: lit)
            }
        }
        if place == rows.count, let new { nameRow(new) }
    }

    @ViewBuilder private func treeRow(_ row: FolderTreeRow, lit: String?) -> some View {
        let path = AutomationsPage.pathInFolder(row.node.path, skill: skill)
        if row.node.isFolder {
            AutomationFolderTreeRow(
                model: model,
                ui: ui,
                slug: entry.slug,
                node: row.node,
                leading: leading(depth: row.depth),
                isExpanded: !state.isCollapsed(folder: path, in: entry.slug),
                isSelected: state.isFolderLit(path, in: entry.slug, lit: lit),
                menuTarget: .folder(path)
            ) { state.toggle(folder: path, in: entry.slug) }
        } else {
            AutomationFileTreeRow(
                model: model,
                ui: ui,
                slug: entry.slug,
                node: row.node,
                isScript: files.contains { $0.path == path && AutomationsPage.isScript($0) },
                note: AutomationsPage.runNote(of: path, automation: entry.automation),
                leading: leading(depth: row.depth),
                isSelected: lit == path,
                menuTarget: .file(path)
            ) {
                if let skill {
                    state.open(file: row.node.path, ofSkill: skill, in: entry.slug)
                } else {
                    state.open(file: row.node.path, in: entry.slug)
                }
            }
        }
    }

    private func nameRow(_ naming: AutomationFileNaming) -> some View {
        SettingsTreeNameRow(
            name: Binding(get: { state.naming?.name ?? "" }, set: { state.typeName($0) }),
            isNew: naming.path == nil,
            problem: naming.problem,
            leading: leading(depth: naming.folder.split(separator: "/").count),
            give: { ui.applyNaming(naming.id) },
            cancel: { state.naming = nil }
        )
        // Opened again, the field takes the focus again.
        .id(naming.id)
    }

    private func leading(depth: Int) -> CGFloat {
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
            AutomationTreeChevron(isExpanded: isExpanded, height: FlowsSettingsMetrics.rowHeight, toggle: toggle)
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
