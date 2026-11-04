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
            ForEach(AutomationsPage.ownRows(of: entry.automation, in: files), id: \.path) { row in
                AutomationFileTreeRow(
                    model: model,
                    file: row,
                    leading: AutomationsMetrics.fileRowLeading,
                    isSelected: isOwnFileLit(row.path, in: entry.slug, files: files),
                    menuTarget: .file(row.path)
                ) { state.open(file: row.path, in: entry.slug) }
            }
            ForEach(AutomationsPage.skills(in: files), id: \.self) { skill in
                AutomationSkillRow(model: model, entry: entry, skill: skill)
                if state.expanded.contains(AutomationsPageState.skillKey(entry.slug, skill)) {
                    ForEach(AutomationsPage.skillFiles(skill, in: files), id: \.path) { row in
                        let path = "\(AutomationsPage.skillsPrefix)\(skill)/\(row.path)"
                        AutomationFileTreeRow(
                            model: model,
                            file: row,
                            leading: AutomationsMetrics.skillFileRowLeading,
                            isSelected: isSkillFileLit(row.path, skill: skill, in: entry.slug, files: files),
                            menuTarget: .file(path)
                        ) { state.open(file: row.path, ofSkill: skill, in: entry.slug) }
                    }
                }
            }
        }
    }

    private func isOwnFileLit(_ path: String, in slug: String, files: [AutomationFileRow]) -> Bool {
        guard state.selection == .automation(slug: slug), state.isFileRowLit, state.section == .general else {
            return false
        }
        let automation = automations.entry(slug: slug)?.automation
        return state.ownTab(in: slug, among: AutomationsPage.ownTabs(of: automation, in: files)) == path
    }

    private func isSkillFileLit(_ path: String, skill: String, in slug: String, files: [AutomationFileRow]) -> Bool {
        guard state.selection == .skill(slug: slug, name: skill), state.isFileRowLit else { return false }
        return state.skillTab(skill, in: slug, among: AutomationsPage.skillFiles(skill, in: files)) == path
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
    var name: String
    var height: CGFloat
    var leading: CGFloat
    var isSelected: Bool
    var menuTarget: AutomationContextMenu.Target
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
                        select()
                        model.automationsPage.contextMenu = AutomationContextMenu(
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
    private var isSelected: Bool {
        state.selection == .automation(slug: entry.slug)
            && (!state.isFileRowLit || !state.expanded.contains(entry.slug))
    }

    var body: some View {
        AutomationTreeRowFrame(
            model: model,
            name: entry.displayName,
            height: FlowsSettingsMetrics.lineRowHeight,
            leading: FlowsSettingsMetrics.rowLeading,
            isSelected: isSelected,
            menuTarget: .automation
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
    var entry: AutomationEntry
    var skill: String
    @Environment(\.settingsFonts) private var fonts

    private var state: AutomationsPageState { model.automationsPage }
    private var key: String { AutomationsPageState.skillKey(entry.slug, skill) }
    private var isExpanded: Bool { state.expanded.contains(key) }
    private var isSelected: Bool {
        state.selection == .skill(slug: entry.slug, name: skill) && (!state.isFileRowLit || !isExpanded)
    }

    var body: some View {
        AutomationTreeRowFrame(
            model: model,
            name: skill,
            height: FlowsSettingsMetrics.lineRowHeight,
            leading: AutomationsMetrics.skillRowLeading,
            isSelected: isSelected,
            menuTarget: .skill(skill)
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
}

/// A file's row: its icon and its path.
private struct AutomationFileTreeRow: View {
    var model: SettingsModel
    var file: AutomationFileRow
    var leading: CGFloat
    var isSelected: Bool
    var menuTarget: AutomationContextMenu.Target
    var select: () -> Void
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        AutomationTreeRowFrame(
            model: model,
            name: file.path,
            height: FlowsSettingsMetrics.rowHeight,
            leading: leading,
            isSelected: isSelected,
            menuTarget: menuTarget,
            select: select
        ) {
            FlowFileIcon(path: file.path, isExecutable: AutomationsPage.isScript(file))
                .padding(.trailing, FlowsSettingsMetrics.iconGap)
            Text(file.path)
                .font(fonts.field)
                .foregroundStyle((isSelected ? Theme.Color.textPrimary : Theme.Color.textBody).color)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(file.path)
        }
    }
}
