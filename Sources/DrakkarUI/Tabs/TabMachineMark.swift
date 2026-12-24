import DrakkarCore
import DrakkarState

/// The machine after the name of a tab of a server's place, on the strip and in its ▾.
///
/// `· dev-1`: the machine's state only in its colour, faint offline, yellow for attention, red for an error. A tab of
/// this Mac has none.
struct TabMachineMark {
    let text: String
    let color: RGBA
    /// `dev-1 · offline since 14:02`.
    let tip: String

    /// The mark of the tabs of `project`; `nil` for this Mac's place.
    init?(of project: ProjectStore, marks: MachineMarks?) {
        guard project.isServerPlace, let summary = marks?.machine(of: .branch(project.project.root.path)) else {
            return nil
        }
        self.init(summary)
    }

    init(_ summary: MachineSummary) {
        text = "· \(summary.name)"
        color =
            switch summary.health.tone {
            case .offline: Theme.Color.textFaint
            case .attention: Theme.Color.statusWaiting
            case .error: Theme.Color.statusError
            case .normal: Theme.Color.textMuted
            }
        tip = "\(summary.name) · \(summary.health.word)"
    }
}

extension TabFace.Note {
    init(_ machine: TabMachineMark) {
        self.init(text: machine.text, color: machine.color, tip: machine.tip)
    }
}
