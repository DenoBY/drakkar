import AppKit
import DrakkarCore
import DrakkarState
import SwiftUI
import UniformTypeIdentifiers

/// Sizes of Settings › Workspaces & Git, from `Settings.dc.html`, block 1 of
/// "Workspaces & Git: Location, типы веток; Workspace settings проекта":
/// type chips 26 tall (`padding: 0 6px 0 10px`, `gap: 6px`, up to 560 wide), the add field 120 wide,
/// project rows 32 tall in a `140px 1fr auto` grid up to 760 wide.
enum WorkspacesSettingsMetrics {
    static let chipHeight: CGFloat = 26
    static let chipLeading: CGFloat = 10
    static let chipTrailing: CGFloat = 6
    static let chipsWidth: CGFloat = 560
    static let chipClose: CGFloat = 11
    static let addWidth: CGFloat = 120
    static let rowHeight: CGFloat = 32
    static let rowNameWidth: CGFloat = 140
    static let rowsWidth: CGFloat = 760
    static let rowIcon: CGFloat = 13
}

/// The branch types as chips: × removes one, + Add types a new one, a drag moves one before another.
struct BranchTypesField: View {
    var types: [String]
    var save: ([String]) -> Void
    @State private var adding = false
    @State private var newType = ""
    @FocusState private var addFocused: Bool
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        WrappingStack(spacing: DesignTokens.Space.s6) {
            ForEach(types, id: \.self) { type in
                chip(type)
            }
            if adding {
                TextField("", text: $newType, prompt: Text("type").foregroundStyle(Theme.Color.textMuted.color))
                    .textFieldStyle(.plain)
                    .font(fonts.mono)
                    .foregroundStyle(Theme.Color.textPrimary.color)
                    .focused($addFocused)
                    .padding(.horizontal, WorkspacesSettingsMetrics.chipLeading)
                    .frame(width: WorkspacesSettingsMetrics.addWidth, height: WorkspacesSettingsMetrics.chipHeight)
                    .modifier(SettingsFieldBackground())
                    .onSubmit(commitNew)
                    .onExitCommand { adding = false }
                    .onChange(of: addFocused) { _, focused in if !focused { commitNew() } }
            } else {
                Button {
                    newType = ""
                    adding = true
                    addFocused = true
                } label: {
                    HStack(spacing: DesignTokens.Space.s4) {
                        SettingsIcon(data: Icon.plus.pathData)
                            .icon(size: WorkspacesSettingsMetrics.chipClose, color: Theme.Color.accentText.color)
                        Text("Add").font(fonts.field).foregroundStyle(Theme.Color.accentText.color)
                    }
                    .frame(height: WorkspacesSettingsMetrics.chipHeight)
                    .padding(.horizontal, DesignTokens.Space.s4)
                    .contentShape(Rectangle())
                }
                .settingsButtonStyle()
                .help("A type offered before the branch name, such as feature")
            }
        }
        .frame(maxWidth: WorkspacesSettingsMetrics.chipsWidth, alignment: .leading)
    }

    private func chip(_ type: String) -> some View {
        HStack(spacing: DesignTokens.Space.s6) {
            Text(type).font(fonts.mono).foregroundStyle(Theme.Color.textPrimary.color)
            Button {
                save(types.filter { $0 != type })
            } label: {
                SettingsIcon(data: Icon.close.pathData)
                    .icon(size: WorkspacesSettingsMetrics.chipClose, color: Theme.Color.textMuted.color, lineWidth: 2)
                    .contentShape(Rectangle())
            }
            .settingsButtonStyle()
            .help("Remove \(type)")
        }
        .padding(.leading, WorkspacesSettingsMetrics.chipLeading)
        .padding(.trailing, WorkspacesSettingsMetrics.chipTrailing)
        .frame(height: WorkspacesSettingsMetrics.chipHeight)
        .modifier(SettingsFieldBackground())
        .draggable(type)
        .dropDestination(for: String.self) { dropped, _ in
            guard let moved = dropped.first, moved != type, types.contains(moved) else { return false }
            save(BranchTypesField.move(moved, before: type, in: types))
            return true
        }
    }

    private func commitNew() {
        guard adding else { return }
        adding = false
        let type = newType.trimmingCharacters(in: .whitespaces)
        guard !type.isEmpty, !types.contains(type), BranchName.isValid(type + "/x") else { return }
        save(types + [type])
    }

    /// The types with `moved` taken out and put back just before `target`.
    static func move(_ moved: String, before target: String, in types: [String]) -> [String] {
        var result = types.filter { $0 != moved }
        let index = result.firstIndex(of: target) ?? result.endIndex
        result.insert(moved, at: index)
        return result
    }
}

/// The PROJECTS list: where each open project's workspace settings come from, and the way to them.
struct ProjectWorkspaceList: View {
    var model: SettingsModel
    var highlighted: Bool
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s12) {
            let projects = model.app.projects
            if projects.isEmpty {
                Text("Open a project to set up its workspaces.")
                    .font(fonts.small)
                    .foregroundStyle(Theme.Color.textMuted.color)
            } else {
                VStack(spacing: DesignTokens.Space.s6) {
                    ForEach(projects, id: \.id) { project in
                        row(project)
                    }
                }
                .frame(maxWidth: WorkspacesSettingsMetrics.rowsWidth)
            }
            Text(
                "Setup, teardown and the files to copy belong to a project. Also in each project’s menu and "
                    + "under New workspace ▾."
            )
            .font(fonts.small)
            .foregroundStyle(Theme.Color.textMuted.color)
            .background(highlighted ? Theme.Color.searchMatch.color : Color.clear)
        }
    }

    private func row(_ project: ProjectStore) -> some View {
        let source = Self.source(of: project.workspaceSettings())
        return HStack(spacing: DesignTokens.Space.s12) {
            HStack(spacing: DesignTokens.Space.s8) {
                SettingsIcon(data: Icon.folder.pathData)
                    .icon(size: WorkspacesSettingsMetrics.rowIcon, color: Theme.Color.textMuted.color)
                Text(project.project.name)
                    .font(fonts.body)
                    .foregroundStyle(Theme.Color.textPrimary.color)
                    .lineLimit(1)
            }
            .frame(width: WorkspacesSettingsMetrics.rowNameWidth, alignment: .leading)
            Text(source.text)
                .font(fonts.monoSmall)
                .foregroundStyle(source.color.color)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                model.openWorkspaceSettings?(project)
            } label: {
                Text("Workspace settings…").font(fonts.small).foregroundStyle(Theme.Color.accentText.color)
            }
            .settingsButtonStyle()
            .help("Setup, teardown and the files copied into \(project.project.name)'s new workspaces")
        }
        .padding(.horizontal, DesignTokens.Space.s10)
        .frame(height: WorkspacesSettingsMetrics.rowHeight)
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).fill(Theme.Color.surfaceTerminal.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).strokeBorder(Theme.Color.borderDivider.color)
        )
    }

    /// Where the settings are stored, as Stored in of Workspace settings names it: `Project`, `This Mac`,
    /// or `nothing set`.
    static func source(of settings: WorkspaceSettingsSnapshot) -> (text: String, color: RGBA) {
        if settings.source == .repoFile { return ("Project", Theme.Color.textBody) }
        let isEmpty =
            settings.setup == nil && settings.teardown == nil && !settings.copyFromRepository
            && settings.copy == WorkspaceConfig.defaultCopy
        return isEmpty ? ("nothing set", Theme.Color.textMuted) : ("This Mac", Theme.Color.textBody)
    }
}

/// Lays out its views in rows, wrapping to the next row when one is full.
struct WrappingStack: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(
                    at: CGPoint(x: x, y: y + (row.height - size.height) / 2),
                    proposal: ProposedViewSize(size)
                )
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = rows[rows.count - 1].indices.isEmpty ? size.width : size.width + spacing
            if rows[rows.count - 1].width + needed > width, !rows[rows.count - 1].indices.isEmpty {
                rows.append(Row())
            }
            var row = rows[rows.count - 1]
            row.width += row.indices.isEmpty ? size.width : size.width + spacing
            row.height = max(row.height, size.height)
            row.indices.append(index)
            rows[rows.count - 1] = row
        }
        return rows
    }
}
