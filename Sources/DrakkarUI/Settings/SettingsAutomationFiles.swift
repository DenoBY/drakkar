import DrakkarCore
import DrakkarState
import SwiftUI

/// The tabs and the editor of an automation's own files.
struct AutomationOwnFiles: View {
    var model: SettingsModel
    var ui: AutomationsPageUI
    var entry: AutomationEntry
    var automation: Automation

    private var state: AutomationsPageState { model.automationsPage }

    var body: some View {
        let rows = state.files[entry.slug] ?? []
        let tabs = AutomationsPage.ownTabs(of: automation, in: rows)
        AutomationFilePart(
            model: model,
            ui: ui,
            entry: entry,
            automation: automation,
            skill: nil,
            tabs: tabs,
            current: state.ownTab(in: entry.slug, among: tabs),
            prefix: ""
        )
    }
}

/// The tabs and the editor of a skill's files.
struct AutomationSkillFiles: View {
    var model: SettingsModel
    var ui: AutomationsPageUI
    var entry: AutomationEntry
    var skill: String

    private var state: AutomationsPageState { model.automationsPage }

    var body: some View {
        let tabs = AutomationsPage.skillFiles(skill, in: state.files[entry.slug] ?? [])
        AutomationFilePart(
            model: model,
            ui: ui,
            entry: entry,
            automation: entry.automation,
            skill: skill,
            tabs: tabs,
            current: state.skillTab(skill, in: entry.slug, among: tabs),
            prefix: "\(AutomationsPage.skillsPrefix)\(skill)/"
        )
    }
}

/// A tab for each file by its path, `+` as the last tab, the path strip, the editor; as the file part of Flows.
private struct AutomationFilePart: View {
    var model: SettingsModel
    var ui: AutomationsPageUI
    var entry: AutomationEntry
    var automation: Automation?
    /// The skill whose files these are, `nil` for the automation's.
    var skill: String?
    var tabs: [AutomationFileRow]
    var current: String
    /// What goes before a tab's path to make its path in the folder.
    var prefix: String
    @FocusState private var isNameFocused: Bool
    @Environment(\.settingsFonts) private var fonts

    private var state: AutomationsPageState { model.automationsPage }
    private var slug: String { entry.slug }
    private var naming: AutomationFileNaming? {
        state.naming.flatMap { $0.skill == skill ? $0 : nil }
    }
    private var fullPath: String { prefix + current }
    private var key: String { AutomationsPageState.textKey(slug, fullPath) }
    /// A skill's own file shows its text under the header, which the fields above edit.
    private var isSkillFile: Bool { skill != nil && current == AutomationSkillFile.fileName }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { scroller in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        ForEach(tabs, id: \.path) { tab($0).id($0.path) }
                        if let naming, naming.path == nil {
                            nameField(naming)
                        } else {
                            addButton
                        }
                    }
                    .frame(height: FlowsSettingsMetrics.tabsHeight)
                    .stopsScrollAtEnds()
                }
                // The open tab stays in sight, whichever way it was opened.
                .onChange(of: current) { _, path in scroller.scrollTo(path) }
                .task(id: tabs.count) { scroller.scrollTo(current) }
            }
            .frame(height: FlowsSettingsMetrics.tabsHeight)
            .background(Theme.Color.surfaceSidebar.color)
            .overlay(alignment: .top) { Theme.Color.borderDivider.color.frame(height: 1) }
            .overlay(alignment: .bottom) { Theme.Color.borderDivider.color.frame(height: 1) }
            if let naming { nameHint(naming) }
            pathStrip
            editor
        }
        // The key holds the version: a change from outside reads the file again.
        .task(id: "\(key)#\(entry.hash ?? "")") { await ui.loadText(fullPath, in: slug) }
    }

    // MARK: - Tabs

    @ViewBuilder private func tab(_ row: AutomationFileRow) -> some View {
        if let naming, naming.path == row.path {
            nameField(naming)
        } else {
            let isCurrent = row.path == current
            HStack(spacing: FlowsSettingsMetrics.tabGap) {
                FlowFileIcon(path: row.path, isExecutable: AutomationsPage.isScript(row))
                Text(row.path)
                    .font(fonts.field)
                    .foregroundStyle((isCurrent ? Theme.Color.textPrimary : Theme.Color.textBody).color)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, FlowsSettingsMetrics.tabPadding)
            .frame(maxWidth: FlowsSettingsMetrics.tabMaxWidth, maxHeight: .infinity)
            .background(isCurrent ? Theme.Color.surfaceTerminal.color : Color.clear)
            .overlay(alignment: .top) {
                if isCurrent { Theme.Color.accent.color.frame(height: FlowsSettingsMetrics.tabAccent) }
            }
            .overlay(alignment: .trailing) { Theme.Color.borderDivider.color.frame(width: 1) }
            .fixedSize(horizontal: true, vertical: false)
            .contentShape(Rectangle())
            .pointerStyle(.link)
            .onTapGesture { open(row.path) }
            .overlay {
                GeometryReader { geometry in
                    FlowRowMenuArea(label: "Menu for \(row.path)") { point in
                        let origin = geometry.frame(in: .named(SettingsAutomationsPage.space)).origin
                        openMenu(row.path, at: CGPoint(x: origin.x + point.x, y: origin.y + point.y))
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(row.path)
            .accessibilityAddTraits(isCurrent ? [.isSelected, .isButton] : .isButton)
            .accessibilityAction { open(row.path) }
            .help(row.path)
        }
    }

    /// Opens a tab; while a name is being typed the tabs wait for it.
    private func open(_ path: String) {
        guard path != current, naming == nil else { return }
        model.openMenu = nil
        state.selectTab(path)
    }

    private func openMenu(_ path: String, at point: CGPoint) {
        if path != current { state.selectTab(path) }
        state.contextMenu = AutomationContextMenu(target: .file(prefix + path), point: point)
        model.openMenu = AutomationsPageState.contextMenuID
    }

    private var addButton: some View {
        Button {
            model.openMenu = nil
            state.startNaming(skill: skill)
        } label: {
            SettingsIcon(data: Icon.plus.pathData)
                .icon(
                    size: FlowsSettingsMetrics.smallIcon,
                    color: Theme.Color.textMuted.color,
                    lineWidth: Icon.plus.strokeWidth
                )
                .frame(width: FlowsSettingsMetrics.tabAddWidth, height: FlowsSettingsMetrics.tabsHeight)
                .contentShape(Rectangle())
        }
        .settingsButtonStyle()
        .accessibilityLabel("Add a file")
    }

    /// The name of a new or renamed file, typed in its tab: Return gives it, Esc or an empty name drops it, leaving
    /// the field gives it too; a name that can't be taken stays here with the reason.
    private func nameField(_ naming: AutomationFileNaming) -> some View {
        HStack(spacing: FlowsSettingsMetrics.tabGap) {
            FlowFileIcon(path: naming.name.isEmpty ? (naming.path ?? "name.md") : naming.name)
            TextField(
                "",
                text: Binding(get: { state.naming?.name ?? "" }, set: { state.typeName($0) }),
                prompt: Text("name.md").foregroundStyle(Theme.Color.textFaint.color)
            )
            .textFieldStyle(.plain)
            .font(fonts.mono)
            .foregroundStyle(Theme.Color.textPrimary.color)
            .focused($isNameFocused)
            .frame(minWidth: FlowsSettingsMetrics.tabNameMinWidth)
            .fixedSize()
            .overlay(alignment: .bottom) { Theme.Color.accent.color.frame(height: 1) }
            .onAppear { isNameFocused = true }
            .onSubmit {
                ui.applyNaming(in: slug)
                isNameFocused = true
            }
            .onExitCommand { state.naming = nil }
            .onChange(of: isNameFocused) { _, focused in
                if !focused { ui.applyNaming(in: slug) }
            }
            .accessibilityLabel(naming.path == nil ? "New file name" : "File name")
        }
        .padding(.horizontal, FlowsSettingsMetrics.tabPadding)
        .frame(maxHeight: .infinity)
        .background(Theme.Color.surfaceTerminal.color)
        .overlay(alignment: .top) { Theme.Color.accent.color.frame(height: FlowsSettingsMetrics.tabAccent) }
        .overlay(alignment: .trailing) { Theme.Color.borderDivider.color.frame(width: 1) }
        // Opened again, the field takes the focus again.
        .id(naming.id)
    }

    /// `the automation already has PROMPT.md   ↵ create · Esc cancel`.
    private func nameHint(_ naming: AutomationFileNaming) -> some View {
        HStack(spacing: DesignTokens.Space.s12) {
            if let problem = naming.problem {
                Text(problem)
                    .font(fonts.small)
                    .foregroundStyle(Theme.Color.statusError.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            KeyHintText(
                naming.path == nil ? FlowsSettingsMetrics.createHints : FlowsSettingsMetrics.renameHints,
                font: fonts.monoSmall
            )
            .layoutPriority(1)
        }
        .padding(FlowsSettingsMetrics.renameHintInsets)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.Color.surfaceSidebar.color)
        .overlay(alignment: .bottom) { Theme.Color.borderDivider.color.frame(height: 1) }
    }

    // MARK: - Path and editor

    /// `>_ scripts/new-messages.sh  run first: before the agent…`.
    private var pathStrip: some View {
        HStack(spacing: DesignTokens.Space.s8) {
            if tabs.first(where: { $0.path == current }).map(AutomationsPage.isScript) == true {
                SettingsIcon(data: Icon.terminal.pathData)
                    .icon(
                        size: FlowsSettingsMetrics.smallIcon,
                        color: Theme.Color.textMuted.color,
                        lineWidth: Icon.terminal.strokeWidth
                    )
            }
            Text(current)
                .font(fonts.monoSmall)
                .foregroundStyle(Theme.Color.textBody.color)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
            Text(AutomationsPage.fileHint(fullPath, of: automation))
                .font(fonts.font(DesignTokens.Text.caption, size: FlowsSettingsMetrics.captionSize))
                .foregroundStyle(Theme.Color.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, DesignTokens.Space.s12)
        .padding(.vertical, DesignTokens.Space.s4)
        .frame(minHeight: FlowsSettingsMetrics.scriptBarHeight)
        .background(Theme.Color.surfaceTerminal.color)
        .overlay(alignment: .bottom) { Theme.Color.borderDivider.color.frame(height: 1) }
    }

    @ViewBuilder private var editor: some View {
        if let data = state.texts[key] {
            if let text = String(bytes: data, encoding: .utf8), !data.contains(0) {
                FlowCodeEditor(
                    text: isSkillFile ? AutomationSkillFile(text: text).body : text,
                    language: SyntaxLanguage.forPath(current),
                    isEditable: true,
                    placeholder: "",
                    preview: preview
                ) { [ui, slug, fullPath, skill, isSkillFile] saved in
                    if isSkillFile, let skill {
                        ui.changeSkillFile(skill, in: slug) { $0.body = saved }
                    } else {
                        ui.saveText(saved, path: fullPath, in: slug)
                    }
                }
                .id(key)
            } else {
                note(((FlowsPage.unreadable(data) ?? .binary).sentence(name: current, use: "show")) + " · read only")
            }
        } else if let reason = state.unreadable[key] {
            note(reason)
        } else {
            Theme.Color.surfaceTerminal.color
        }
    }

    /// A skill's file finds its files in its own folder and goes no further; an automation's reads all of its folder.
    private var preview: FlowCodePreview? {
        let rows = state.files[slug] ?? []
        return FlowCodePreview.automationFile(
            current,
            key: key,
            files: skill == nil ? AutomationsPage.linkableFiles(of: automation, in: rows) : tabs.map(\.path),
            modes: state.editorModes,
            cycleKeys: Keymap.keys(ofCommand: "markdownPreview", in: model.app.settings.keymap),
            read: { [automations = model.app.automations, prefix, slug] path in
                try? await automations.read(prefix + path, in: slug)
            },
            openFile: { [model, state, slug, skill, automation] path in
                guard state.openLinkedFile(path, fromSkill: skill, in: slug, automation: automation) else { return }
                model.openMenu = nil
            }
        )
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(fonts.small)
            .foregroundStyle(Theme.Color.textMuted.color)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.Color.surfaceTerminal.color)
    }
}
