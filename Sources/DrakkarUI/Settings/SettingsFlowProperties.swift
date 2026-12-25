import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// The properties of a selected line, as `FlowsPage.paneRows` lists them, each
/// with its muted line under the control.
struct FlowLineProperties: View {
    var model: SettingsModel
    var ui: FlowsPageUI
    var flow: Flow
    var line: FlowLine
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        VStack(alignment: .leading, spacing: FlowsSettingsMetrics.propRowGap) {
            ForEach(FlowsPage.paneRows, id: \.self) { row in
                FlowPropertyRow(
                    label: label(row),
                    caption: FlowsPage.caption(for: row, of: line, in: flow),
                    // The set row's only caption says its set is off.
                    captionColor: row == .set ? Theme.Color.statusWaiting : Theme.Color.textMuted
                ) {
                    control(row)
                }
            }
        }
        .padding(FlowsSettingsMetrics.propsInsets)
    }

    private func change(_ edit: @escaping (inout FlowLine) -> Void) {
        ui.actions.change(line.id, in: flow.slug, edit)
    }

    private func label(_ row: FlowPaneRow) -> String {
        switch row {
        case .kind: "Kind"
        case .set: "Set"
        }
    }

    // MARK: - Controls

    @ViewBuilder private func control(_ row: FlowPaneRow) -> some View {
        switch row {
        case .kind: kindRow
        case .set: setRow
        }
    }

    private var kindRow: some View {
        HStack(spacing: FlowsSettingsMetrics.controlGap) {
            Text(FlowsPage.kindLabel(of: line))
                .font(fonts.field)
                .foregroundStyle(Theme.Color.textBody.color)
                .fixedSize()
            Text(FlowsPage.path(of: line))
                .font(fonts.monoSmall)
                .foregroundStyle(Theme.Color.textMuted.color)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private static let noSet = "+none"

    @ViewBuilder private var setRow: some View {
        select(
            "set",
            options: [SettingsOption(id: Self.noSet, label: "None", note: "top of the flow")]
                + flow.groups.map { SettingsOption(id: $0.id, label: $0.name.isEmpty ? $0.id : $0.name) },
            selected: line.group.flatMap { flow.group($0)?.id } ?? Self.noSet,
            width: FlowsSettingsMetrics.setWidth
        ) { id in
            model.flowsPage.keepSelectionInSight(in: flow.slug)
            change { $0.group = id == Self.noSet ? nil : id }
        }
    }

    // MARK: - Select

    private func select(
        _ name: String,
        options: [SettingsOption],
        selected: String,
        width: CGFloat,
        listWidth: CGFloat? = nil,
        monoLabels: Bool = false,
        pick: @escaping (String) -> Void
    ) -> some View {
        let menu = FlowMenu.select(name)
        return SettingsSelect(
            options: options,
            selected: selected,
            width: width,
            listWidth: listWidth,
            compact: true,
            ticksCurrent: true,
            monoLabels: monoLabels,
            isOpen: Binding(
                get: { model.openMenu == menu },
                set: { isOpen in
                    if isOpen { ui.endEditing() }
                    model.openMenu = isOpen ? menu : nil
                }
            ),
            pick: pick
        )
        .accessibilityLabel(name.capitalized)
        .accessibilityValue(options.first { $0.id == selected }?.label ?? "")
    }
}
