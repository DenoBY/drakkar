import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// Sizes of Settings › Files.
private enum FilesPageMetrics {
    static let rowHeight = DesignTokens.Size.control
    static let rowPadding = DesignTokens.Space.s8
    static let nested: CGFloat = DesignTokens.Space.s16
    static let removeSide: CGFloat = DesignTokens.Size.s18
    static let removeIcon: CGFloat = 11
    static let chevron: CGFloat = 10
    static let toolbarHeight: CGFloat = DesignTokens.Size.s30
    static let addSide: CGFloat = DesignTokens.Size.s24
    static let addIcon: CGFloat = 14
    /// Rows the list shows before it scrolls.
    static let visibleRows = 11
    static let bottomPadding: CGFloat = DesignTokens.Space.s28
}

/// A row of a list of Settings › Files, as selection and ⌫ know it.
private enum FilesRowID: Hashable {
    case added(String)
    case builtIn(String)
    case mark(root: String, line: String)
}

/// Settings › Files: the folders the Files tree, Open file and Find in files leave out, in every project or in one.
struct FilesPage: View {
    @Bindable var model: SettingsModel
    @Environment(\.settingsFonts) private var fonts
    @State private var showsBuiltIns = false
    @State private var selection: FilesRowID?
    @State private var adding = false
    @State private var newLine = ""
    @FocusState private var fieldFocused: Bool
    @FocusState private var listFocused: Bool

    private var stored: ExcludedFolderSettings { model.settings.excludedFolders }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s24) {
            SettingsGroup(title: "IN EVERY PROJECT") {
                VStack(alignment: .leading, spacing: DesignTokens.Space.s8) {
                    everyProject
                    hint
                }
            }
            .id(SettingsKey.excludedFolders.rawValue)
            SettingsGroup(title: "IN ONE PROJECT") {
                oneProject
            }
        }
        .padding(.bottom, FilesPageMetrics.bottomPadding)
        .focusable()
        .focused($listFocused)
        .focusEffectDisabled()
        .onKeyPress(.delete) { removeSelected() ? .handled : .ignored }
        .onKeyPress(.deleteForward) { removeSelected() ? .handled : .ignored }
    }

    // MARK: - In every project

    private var everyProject: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if adding { editRow }
                    ForEach(stored.added, id: \.self) { line in
                        row(.added(line), line: line, remove: "Remove") { remove(added: line) }
                    }
                    builtInRow
                    if showsBuiltIns {
                        ForEach(stored.builtIns, id: \.self) { line in
                            row(.builtIn(line), line: line, indent: 1, remove: "Remove") { remove(builtIn: line) }
                        }
                    }
                }
                .padding(DesignTokens.Space.s4)
            }
            .frame(maxHeight: FilesPageMetrics.rowHeight * CGFloat(FilesPageMetrics.visibleRows))
            .fixedSize(horizontal: false, vertical: true)
            toolbar
        }
        .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.md).fill(Theme.Color.surfaceTerminal.color))
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.md))
        .overlay(RoundedRectangle(cornerRadius: DesignTokens.Radius.md).strokeBorder(Theme.Color.borderDivider.color))
    }

    /// `› Built-in  node_modules, vendor, .idea, dist +17`; open, the count; removed ones and Restore at the right.
    private var builtInRow: some View {
        let kept = stored.builtIns
        let names = ExcludedFolders(patterns: ["node_modules", "/vendor", ".idea", "/dist"].filter(kept.contains))
            .names(4)
        let rest = kept.count - names.count
        let summary = showsBuiltIns ? "\(kept.count)" : names.joined(separator: ", ") + (rest > 0 ? " +\(rest)" : "")
        return HStack(spacing: DesignTokens.Space.s8) {
            SettingsIcon(data: (showsBuiltIns ? Icon.chevronDown : Icon.chevronRight).pathData)
                .icon(
                    size: FilesPageMetrics.chevron,
                    color: Theme.Color.textMuted.color,
                    lineWidth: Icon.chevronDown.strokeWidth
                )
            Text("Built-in").font(fonts.body).foregroundStyle(Theme.Color.textBody.color)
            Text(summary).font(fonts.small).foregroundStyle(Theme.Color.textMuted.color).lineLimit(1)
            Spacer(minLength: DesignTokens.Space.s8)
            if !stored.removedBuiltIns.isEmpty {
                let count = stored.removedBuiltIns.count
                Text("\(count) built-in removed ·").font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
                SettingsLink(title: "Restore") { restoreBuiltIns() }
            }
        }
        .padding(.horizontal, FilesPageMetrics.rowPadding)
        .frame(height: FilesPageMetrics.rowHeight)
        .contentShape(Rectangle())
        .onTapGesture { showsBuiltIns.toggle() }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(showsBuiltIns ? "Built-in, \(kept.count), open" : "Built-in, \(summary)")
    }

    /// The row `+` opens on top of the list: ↵ adds, Esc cancels.
    private var editRow: some View {
        TextField("", text: $newLine, prompt: Text("storage/app").foregroundStyle(Theme.Color.textMuted.color))
            .textFieldStyle(.plain)
            .font(fonts.mono)
            .foregroundStyle(Theme.Color.textPrimary.color)
            .focused($fieldFocused)
            .padding(.horizontal, FilesPageMetrics.rowPadding)
            .frame(height: FilesPageMetrics.rowHeight)
            .overlay(RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).strokeBorder(Theme.Color.accent.color))
            .onSubmit(add)
            .onExitCommand(perform: cancelAdding)
            .onAppear { fieldFocused = true }
            .accessibilityLabel("New excluded folder")
    }

    private var toolbar: some View {
        HStack(spacing: 0) {
            SettingsIconButton(
                icon: .plus,
                name: "Add a folder",
                side: FilesPageMetrics.addSide,
                iconSize: FilesPageMetrics.addIcon
            ) {
                adding = true
                newLine = ""
                selection = nil
            }
            Spacer()
        }
        .padding(.horizontal, DesignTokens.Space.s4)
        .frame(height: FilesPageMetrics.toolbarHeight)
        .background(Theme.Color.surfaceChrome.color)
        .overlay(alignment: .top) { Rectangle().fill(Theme.Color.borderDivider.color).frame(height: 1) }
    }

    /// The rule of a line; while adding, the keys, or why the line can't go in.
    @ViewBuilder private var hint: some View {
        if adding, let problem = stored.problem(adding: newLine)?.message {
            Text(problem).font(fonts.small).foregroundStyle(Theme.Color.statusError.color)
        } else if adding {
            Text("↵ add · Esc cancel").font(fonts.mono).foregroundStyle(Theme.Color.textMuted.color)
        } else {
            HStack(spacing: 0) {
                ruleExample("node_modules", " any depth · ")
                ruleExample("/vendor", " root only · ")
                ruleExample("storage/app", " that path")
            }
        }
    }

    /// A line of the rule's example in mono, then what it means, muted.
    private func ruleExample(_ line: String, _ meaning: String) -> some View {
        HStack(spacing: 0) {
            Text(line).font(fonts.mono).foregroundStyle(Theme.Color.textBody.color)
            Text(meaning).font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
        }
    }

    // MARK: - In one project

    @ViewBuilder private var oneProject: some View {
        let projects = model.app.preferences.excludedFolderProjects
        if projects.isEmpty {
            Text("None yet. Right-click a folder in a project’s Files tree › Mark as excluded.")
                .font(fonts.small)
                .foregroundStyle(Theme.Color.textMuted.color)
        } else {
            VStack(alignment: .leading, spacing: DesignTokens.Space.s8) {
                SettingsListCard {
                    ForEach(projects) { project in
                        projectHeader(project)
                        ForEach(project.marks.excluded, id: \.self) { line in
                            row(.mark(root: project.id, line: line), line: line, indent: 1, remove: "Remove") {
                                model.app.preferences.removeExcludedFolderMark(line, of: project.root)
                            }
                        }
                        ForEach(project.marks.included, id: \.self) { line in
                            row(
                                .mark(root: project.id, line: line),
                                line: line,
                                note: "not excluded",
                                indent: 1,
                                remove: "Exclude again"
                            ) { model.app.preferences.removeExcludedFolderMark(line, of: project.root) }
                        }
                    }
                }
                Text("Marked in a project’s Files tree: right-click a folder › Mark as excluded or Cancel exclusion.")
                    .font(fonts.small)
                    .foregroundStyle(Theme.Color.textMuted.color)
            }
        }
    }

    private func projectHeader(_ project: ExcludedFolderProject) -> some View {
        HStack(spacing: DesignTokens.Space.s8) {
            Text(project.name).font(fonts.body).foregroundStyle(Theme.Color.textPrimary.color)
            Text(project.shownRoot)
                .font(fonts.mono)
                .foregroundStyle(Theme.Color.textMuted.color)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, FilesPageMetrics.rowPadding)
        .frame(height: FilesPageMetrics.rowHeight)
    }

    // MARK: - Rows

    private func row(
        _ id: FilesRowID,
        line: String,
        note: String? = nil,
        indent: Int = 0,
        remove: String,
        action: @escaping () -> Void
    ) -> some View {
        FilesPageRow(
            line: line,
            note: note,
            indent: CGFloat(indent) * FilesPageMetrics.nested,
            isSelected: selection == id,
            removeName: remove,
            select: {
                selection = id
                listFocused = true
            },
            remove: action
        )
    }

    // MARK: - Actions

    private func add() {
        let line = newLine.trimmingCharacters(in: .whitespaces)
        guard let problem = stored.problem(adding: line) else {
            model.update { $0.excludedFolders.added.insert(line, at: 0) }
            cancelAdding()
            return
        }
        // An empty line adds nothing and closes the row; another problem stays for the user to fix.
        if problem == .empty { cancelAdding() }
    }

    private func cancelAdding() {
        adding = false
        newLine = ""
        fieldFocused = false
    }

    private func remove(added line: String) {
        model.update { $0.excludedFolders.added.removeAll { $0 == line } }
        if selection == .added(line) { selection = nil }
    }

    private func remove(builtIn line: String) {
        model.update { settings in
            if !settings.excludedFolders.removedBuiltIns.contains(line) {
                settings.excludedFolders.removedBuiltIns.append(line)
            }
        }
        if selection == .builtIn(line) { selection = nil }
    }

    private func restoreBuiltIns() {
        model.update { $0.excludedFolders.removedBuiltIns = [] }
    }

    /// ⌫ on the selected row takes it off, as its × does.
    private func removeSelected() -> Bool {
        guard !adding, let selection else { return false }
        switch selection {
        case .added(let line): remove(added: line)
        case .builtIn(let line): remove(builtIn: line)
        case .mark(let root, let line):
            guard let project = model.app.preferences.excludedFolderProjects.first(where: { $0.id == root }) else {
                return false
            }
            model.app.preferences.removeExcludedFolderMark(line, of: project.root)
            self.selection = nil
        }
        return true
    }
}

/// One line of a list: the folder in mono, a muted note after it, × at its end on hover and when selected.
private struct FilesPageRow: View {
    var line: String
    var note: String?
    var indent: CGFloat
    var isSelected: Bool
    var removeName: String
    var select: () -> Void
    var remove: () -> Void
    @Environment(\.settingsFonts) private var fonts
    @State private var hovering = false

    var body: some View {
        HStack(spacing: DesignTokens.Space.s8) {
            Text(line).font(fonts.mono).foregroundStyle(Theme.Color.textPrimary.color).lineLimit(1)
            if let note {
                Text(note).font(fonts.small).foregroundStyle(Theme.Color.textMuted.color)
            }
            Spacer(minLength: DesignTokens.Space.s8)
            if hovering || isSelected {
                SettingsIconButton(
                    icon: .close,
                    name: removeName,
                    side: FilesPageMetrics.removeSide,
                    iconSize: FilesPageMetrics.removeIcon,
                    action: remove
                )
            }
        }
        .padding(.leading, FilesPageMetrics.rowPadding + indent)
        .padding(.trailing, FilesPageMetrics.rowPadding)
        .frame(height: FilesPageMetrics.rowHeight)
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                .fill(isSelected ? Theme.Color.surfaceSelected.color : Color.clear)
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: select)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(note.map { "\(line), \($0)" } ?? line)
    }
}
