import AppKit
import DrakkarCore
import DrakkarState
import SwiftUI

/// The Remove from <machine> card.
struct RemoveFromMachineView: View {
    var model: RemoveFromMachineModel
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        let facts = model.facts
        VStack(alignment: .leading, spacing: 0) {
            Text("Remove \(facts.project) from \(facts.machine)?").font(fonts.title)
                .foregroundStyle(Theme.Color.textPrimary.color)
                .padding(.horizontal, DesignTokens.Space.s16)
                .frame(height: Metrics.dialogTitleHeight)
            Theme.Color.borderDivider.color.frame(height: 1)
            MachineCardBody {
                VStack(alignment: .leading, spacing: MachineMetrics.blockGap) {
                    MachineText.rich(
                        "`\(facts.path)` goes to the Trash on \(facts.machine); you can undo. \(facts.project) stays on "
                            + "its other machines, its Backlog too.",
                        fonts: fonts
                    )
                    .foregroundStyle(Theme.Color.textBody.color)
                    .fixedSize(horizontal: false, vertical: true)
                    if let problem = model.problem { ProblemBox(reason: problem) }
                    if model.reasonOff == nil, !model.losses.isEmpty {
                        VStack(alignment: .leading, spacing: DesignTokens.Space.s6) {
                            Text("Goes with it").font(fonts.field).foregroundStyle(Theme.Color.textMuted.color)
                            ForEach(model.losses, id: \.self) { line in
                                HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Space.s8) {
                                    StatusDot(style: .waiting).alignmentGuide(.firstTextBaseline) { $0[.bottom] }
                                    MachineText.rich(line, fonts: fonts).foregroundStyle(Theme.Color.textBody.color)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, DesignTokens.Space.s16)
                .padding(.top, MachineMetrics.bodyTop)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            CardFooter(hints: [KeyHint("⌘↵", "remove"), KeyHint("Esc", "cancel")]) {
                EmptyView()
            } buttons: {
                KitButton(title: "Cancel", style: .plain) { model.onClose() }
                KitButton(title: "Remove", style: .danger, isEnabled: model.reasonOff == nil && !model.isRemoving) {
                    model.confirm()
                }
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .frame(width: MachineMetrics.removeWidth)
        .background(Theme.Color.surfaceChrome.color)
    }
}
