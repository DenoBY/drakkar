import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI
import UniformTypeIdentifiers

/// Sizes of Settings › Workspaces & Git: type chips 26 tall (`padding: 0 6px 0 10px`, `gap: 6px`, up to 560 wide), the add field 120 wide,
/// project rows 32 tall in a `140px 1fr auto` grid up to 760 wide.
enum WorkspacesSettingsMetrics {
    static let chipHeight: CGFloat = DesignTokens.Size.s26
    static let chipLeading: CGFloat = DesignTokens.Space.s10
    static let chipTrailing: CGFloat = DesignTokens.Space.s6
    static let chipsWidth = Scale.length(560)
    static let chipClose: CGFloat = 11
    static let chipCloseStroke: CGFloat = 2
    static let addWidth = Scale.length(120)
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
                    .modifier(SettingsFieldBackground(focused: addFocused))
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
                    .icon(
                        size: WorkspacesSettingsMetrics.chipClose,
                        color: Theme.Color.textMuted.color,
                        lineWidth: WorkspacesSettingsMetrics.chipCloseStroke
                    )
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

/// Lays out its views in rows, wrapping to the next row when one is full.
struct WrappingStack: Layout {
    var spacing: CGFloat
    /// The gap between rows; `spacing` when `nil`.
    var rowSpacing: CGFloat?

    private var rowGap: CGFloat { rowSpacing ?? spacing }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + rowGap * CGFloat(max(0, rows.count - 1))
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
            y += row.height + rowGap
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
