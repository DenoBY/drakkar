import AppKit
import DrakkarCore
import Observation
import SwiftUI

/// What removing a project's place from a machine would lose, as the machine told.
package struct PlaceRemovalFacts: Hashable, Sendable {
    package var project: String
    package var machine: String
    /// The place's folder there: `~/projects/drakkar`.
    package var path: String
    /// Workspaces of the project still on the machine: while any is, the place stays.
    package var workspaces = 0
    /// Files changed in the main checkout and not committed.
    package var uncommitted = 0
    /// Local branches neither origin nor another place has.
    package var branchesOnlyHere: [String] = []
    /// Automations of the machine that read the project.
    package var automations: [String] = []

    package init(project: String, machine: String, path: String) {
        self.project = project
        self.machine = machine
        self.path = path
    }
}

/// Remove <project> from <machine>: the place goes to the machine's Trash with Undo; the project and its other
/// places stay.
@Observable
@MainActor
package final class RemoveFromMachineModel {
    package let facts: PlaceRemovalFacts
    @ObservationIgnored package var onClose: () -> Void = {}
    /// Removes the place; the connection posts the notice with Undo.
    @ObservationIgnored private let remove: () -> Void

    package init(facts: PlaceRemovalFacts, remove: @escaping () -> Void) {
        self.facts = facts
        self.remove = remove
    }

    /// Why Remove is off: workspaces still there.
    package var reasonOff: String? {
        guard facts.workspaces > 0 else { return nil }
        let count = facts.workspaces
        return "\(facts.machine) still has \(count) workspace\(count == 1 ? "" : "s") of \(facts.project): merge or "
            + "delete \(count == 1 ? "it" : "them") first."
    }

    /// What goes with the folder, each line in its own words: uncommitted changes, branches, automations.
    package var losses: [String] {
        var lines: [String] = []
        if facts.uncommitted > 0 {
            let count = facts.uncommitted
            lines.append("\(count) uncommitted change\(count == 1 ? "" : "s") in its main checkout")
        }
        if !facts.branchesOnlyHere.isEmpty {
            lines.append(
                "Branches only on \(facts.machine), not in origin: "
                    + facts.branchesOnlyHere.map { "`\($0)`" }.joined(separator: ", ")
            )
        }
        if !facts.automations.isEmpty {
            lines.append(
                "Automations on \(facts.machine) that read it: \(facts.automations.joined(separator: ", ")); they "
                    + "run without it"
            )
        }
        return lines
    }

    /// Remove: the place goes to the Trash of its machine, unless workspaces are still there.
    package func confirm() {
        guard reasonOff == nil else { return }
        remove()
        onClose()
    }
}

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
            VStack(alignment: .leading, spacing: MachineMetrics.blockGap) {
                MachineText.rich(
                    "`\(facts.path)` goes to the Trash on \(facts.machine); you can undo. \(facts.project) stays on "
                        + "its other machines, its Backlog too.",
                    fonts: fonts
                )
                .foregroundStyle(Theme.Color.textBody.color)
                .fixedSize(horizontal: false, vertical: true)
                if let reason = model.reasonOff {
                    ProblemBox(reason: reason)
                } else if !model.losses.isEmpty {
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
            CardFooter(hints: [KeyHint("⌘↵", "remove"), KeyHint("Esc", "cancel")]) {
                EmptyView()
            } buttons: {
                MachineButton(title: "Cancel", kind: .plain) { model.onClose() }
                MachineButton(title: "Remove", kind: .danger, isEnabled: model.reasonOff == nil) { model.confirm() }
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .frame(width: MachineMetrics.removeWidth)
        .background(Theme.Color.surfaceChrome.color)
    }
}
