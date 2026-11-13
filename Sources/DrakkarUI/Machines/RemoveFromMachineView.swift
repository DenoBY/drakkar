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
    package private(set) var facts: PlaceRemovalFacts
    /// The window has tabs open on the place: the user closes them first, Drakkar does not.
    package private(set) var tabsOpen: Bool
    /// The folder changed between the card's read and Remove: nothing went, and ``facts`` is what it holds now.
    package private(set) var changed = false
    /// A Remove under way, until the machine answers.
    package private(set) var isRemoving = false
    @ObservationIgnored package var onClose: () -> Void = {}
    /// Removes the place; the connection tells the model how it went and posts the notice with Undo.
    @ObservationIgnored private let remove: (RemoveFromMachineModel) -> Void

    package init(
        facts: PlaceRemovalFacts,
        tabsOpen: Bool = false,
        remove: @escaping (RemoveFromMachineModel) -> Void
    ) {
        self.facts = facts
        self.tabsOpen = tabsOpen
        self.remove = remove
    }

    /// Why Remove is off: workspaces still there, or tabs open on the place.
    package var reasonOff: String? {
        if facts.workspaces > 0 {
            let count = facts.workspaces
            return "\(facts.machine) still has \(count) workspace\(count == 1 ? "" : "s") of \(facts.project): merge "
                + "or delete \(count == 1 ? "it" : "them") first."
        }
        if tabsOpen { return "Close the tabs of \(facts.project) on \(facts.machine) first." }
        return nil
    }

    /// The red line of the card: why Remove is off, or that the folder changed and the card read it again.
    package var problem: String? {
        reasonOff ?? (changed ? "\(facts.project) on \(facts.machine) changed: look again" : nil)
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

    /// Remove: the place goes to the Trash of its machine, unless workspaces or tabs are still there.
    package func confirm() {
        guard reasonOff == nil, !isRemoving else { return }
        isRemoving = true
        remove(self)
    }

    // MARK: - What the machine answered

    /// The place went: the card closes.
    package func removed() {
        isRemoving = false
        onClose()
    }

    /// The folder holds other work than the card showed: nothing went, the card shows what goes with it now.
    package func changed(to facts: PlaceRemovalFacts) {
        self.facts = facts
        changed = true
        isRemoving = false
    }

    /// Tabs opened on the place meanwhile.
    package func refusedForTabs() {
        tabsOpen = true
        isRemoving = false
    }

    /// It did not go for another reason, which the log keeps: Remove may be pressed again.
    package func failed() {
        isRemoving = false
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
                MachineButton(title: "Cancel", kind: .plain) { model.onClose() }
                MachineButton(title: "Remove", kind: .danger, isEnabled: model.reasonOff == nil && !model.isRemoving) {
                    model.confirm()
                }
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .frame(width: MachineMetrics.removeWidth)
        .background(Theme.Color.surfaceChrome.color)
    }
}
