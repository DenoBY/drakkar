import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// A selected group: its name and About edited in place, what it holds, Ungroup.
struct FlowGroupPane: View {
    var model: SettingsModel
    var ui: FlowsPageUI
    var flow: Flow
    var group: FlowGroup
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FlowPaneHead(
                icon: .folder,
                name: group.name,
                namePlaceholder: "Group name",
                about: group.about,
                aboutPlaceholder: "What the group is for, in one line",
                focusesName: isRenamed,
                rename: { name in change { $0.name = name } },
                describe: { about in change { $0.about = about } }
            )
            .onAppear(perform: takeRename)
            .onChange(of: ui.renaming) { _, _ in takeRename() }
            VStack(alignment: .leading, spacing: FlowsSettingsMetrics.propRowGap) {
                FlowPropertyRow(label: "Lines") {
                    Text(summary).font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                }
            }
            .padding(FlowsSettingsMetrics.propsInsets)
            FlowProblemLine(model: model, id: FlowProblem.groupLine(group.id))
            Spacer(minLength: 0)
            FlowFooter {
                KitButton(title: "Ungroup") { ui.delete(.group(group.id, in: nil), in: flow.slug) }
                Spacer(minLength: 0)
            }
        }
    }

    /// `1 skill · 2 hooks`, `Empty`.
    private var summary: String {
        let words = FlowsPage.summary(ofGroup: group.id, in: flow)
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    private func change(_ edit: @escaping (inout FlowGroup) -> Void) {
        ui.actions.changeGroup(group.id, in: flow.slug, edit)
    }

    private var isRenamed: Bool { ui.renaming?.group == group.id }

    private func takeRename() {
        guard isRenamed else { return }
        Task { ui.renaming = nil }
    }
}
