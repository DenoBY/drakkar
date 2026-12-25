import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// A selected set: its name and About edited in place, what it holds, Delete set.
struct FlowSetPane: View {
    var model: SettingsModel
    var ui: FlowsPageUI
    var flow: Flow
    var set: FlowGroup
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FlowPaneHead(
                icon: .folder,
                name: set.name,
                namePlaceholder: "Set name",
                about: set.about,
                aboutPlaceholder: "What the set is for, in one line",
                focusesName: ui.renaming == .set(set.id),
                rename: { name in change { $0.name = name } },
                describe: { about in change { $0.about = about } }
            )
            .onAppear(perform: takeRename)
            .onChange(of: ui.renaming) { _, _ in takeRename() }
            VStack(alignment: .leading, spacing: FlowsSettingsMetrics.propRowGap) {
                FlowPropertyRow(label: "Lines", caption: nil) {
                    Text(summary).font(fonts.field).foregroundStyle(Theme.Color.textBody.color)
                }
            }
            .padding(FlowsSettingsMetrics.propsInsets)
            FlowProblemLine(model: model, id: FlowProblem.setLine(set.id))
            Spacer(minLength: 0)
            FlowFooter {
                Spacer(minLength: 0)
                FlowDeleteButton(title: "Delete set") { ui.delete(.set(set.id), in: flow.slug) }
            }
        }
    }

    /// `1 skill · 2 checks`, `Empty`.
    private var summary: String {
        let words = FlowsPage.summary(ofGroup: set.id, in: flow)
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    private func change(_ edit: @escaping (inout FlowGroup) -> Void) {
        ui.actions.changeSet(set.id, in: flow.slug, edit)
    }

    private func takeRename() {
        guard ui.renaming == .set(set.id) else { return }
        Task { ui.renaming = nil }
    }
}
