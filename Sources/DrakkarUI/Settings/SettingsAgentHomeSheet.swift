import DrakkarCore
import DrakkarModel
import SwiftUI

/// Sizes of the Import › Agents and skills sheet: the width of the flow menus' lists (Projects… is
/// 320), a list that scrolls past ten rows.
private enum AgentHomeSheetMetrics {
    static let width = Scale.length(460)
    static let listHeight = Scale.length(320)
}

/// Import › Agents and skills from the agent's home folder….
///
/// Ticked agents become roles, skills and commands become skills of the flow; what a line cannot keep
/// is named under it. The folder is only read.
struct AgentHomeSheet: View {
    var flowName: String
    /// The agent's home folder as shown, such as `~/.claude`.
    var homeFolder: String
    var items: [AgentHomeItem]
    @Binding var picked: Set<String>
    var add: () -> Void
    var cancel: () -> Void
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s12) {
            Text("Agents and skills from \(homeFolder)").font(fonts.title)
                .foregroundStyle(Theme.Color.textPrimary.color)
            Text("Ticked ones are copied into “\(flowName)” as roles and skills; the originals stay as they are.")
                .font(fonts.small)
                .foregroundStyle(Theme.Color.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: DesignTokens.Space.s6) {
                    ForEach(items) { item in
                        row(item)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, DesignTokens.Space.s20)
                .chromeScrollers()
            }
            .frame(height: AgentHomeSheetMetrics.listHeight)
            // The list reaches the sheet's sides, so the scroller lies at its edge, off the rows.
            .padding(.horizontal, -DesignTokens.Space.s20)
            HStack(spacing: DesignTokens.Space.s10) {
                Spacer()
                MachineButton(title: "Cancel", kind: .plain, action: cancel).keyboardShortcut(.cancelAction)
                MachineButton(
                    title: picked.isEmpty ? "Add" : "Add \(picked.count)",
                    kind: .primary,
                    isEnabled: !picked.isEmpty,
                    action: add
                )
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(DesignTokens.Space.s20)
        .frame(width: AgentHomeSheetMetrics.width)
        .background(Theme.Color.surfaceChrome.color)
    }

    private func row(_ item: AgentHomeItem) -> some View {
        let isOn = picked.contains(item.id)
        let toggle: () -> Void = {
            if isOn { picked.remove(item.id) } else { picked.insert(item.id) }
        }
        return HStack(alignment: .top, spacing: DesignTokens.Space.s8) {
            MachineCheckbox(isOn: isOn, toggle: toggle)
                .accessibilityLabel(item.line.title)
                .padding(.top, DesignTokens.Space.s2)
            VStack(alignment: .leading, spacing: DesignTokens.Space.s2) {
                HStack(spacing: DesignTokens.Space.s8) {
                    Text(item.line.title).font(fonts.field).foregroundStyle(Theme.Color.textPrimary.color)
                    Text("\(kindName(item.kind)) · \(homeFolder)/\(item.path)")
                        .font(fonts.monoSmall)
                        .foregroundStyle(Theme.Color.textMuted.color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if !item.dropped.isEmpty {
                    Text("Leaves out: \(item.dropped.joined(separator: ", "))")
                        .font(fonts.small)
                        .foregroundStyle(Theme.Color.textMuted.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        // The whole line ticks, as a checkbox's title does.
        .contentShape(Rectangle())
        .clickablePointer()
        .onTapGesture(perform: toggle)
    }

    private func kindName(_ kind: AgentHomeItem.Kind) -> String {
        switch kind {
        case .agent: "role"
        case .skill: "skill"
        case .command: "skill from a command"
        }
    }
}
