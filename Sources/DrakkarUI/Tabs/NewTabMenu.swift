import DrakkarModel
import DrakkarState

/// A machine's part of the "+" menu of a project on a server: its name over Claude and Shell, which open a tab in
/// the main checkout there.
struct NewTabSection {
    /// The machine's name as Settings › Machines shows it: `This Mac`, `HardBox`.
    var machine: String
    /// The branch of the machine's main checkout, the last known one while the machine does not answer; the
    /// folder's name outside git.
    var branch: String
    var icon: Icon
    /// Why the rows are grey: `HardBox is offline since 22:53`; `nil` while the machine answers.
    var refusal: String?
    /// The machine of the place the strip shows: ↵ opens a shell there while it answers.
    var isHere: Bool
    /// Opens a tab of the kind in the main checkout there.
    var open: (AgentKind) -> Void
}

enum NewTabMenu {
    /// The rows of the "+" menu of a project on several machines: a section per machine, This Mac first, then the
    /// servers as Settings › Machines lists them, each with its agents and Shell.
    ///
    /// The digits run on through the sections. A machine that does not answer keeps its place, its rows and digits
    /// grey and its refusal in their tooltip. ↵ opens a shell on the machine of the place shown, or, while that one
    /// does not answer, on the first that does.
    ///
    /// - Parameters:
    ///   - sections: The machines of the project's places, in any order.
    ///   - order: The machines' names in the order of Settings › Machines, This Mac first.
    /// - Returns: The menu's entries, sections parted by dividers.
    static func entries(_ sections: [NewTabSection], order: [String]) -> [MenuEntry] {
        let rank = { (section: NewTabSection) in order.firstIndex(of: section.machine) ?? order.count }
        let sorted = sections.enumerated()
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
            .map(\.element)
        let answering = sorted.filter { $0.refusal == nil }
        let returnMachine = (answering.first(where: \.isHere) ?? answering.first)?.machine
        var entries: [MenuEntry] = []
        var number = 0
        for section in sorted {
            if !entries.isEmpty { entries.append(.divider) }
            entries.append(.header(section.machine.uppercased(), trailingIcon: section.icon, trailing: section.branch))
            for kind in AgentKind.agents + [.shell] {
                number += 1
                let key = String(number)
                var item = MenuItem(kind.name.capitalized, glyph: kind.mark, key: key) { section.open(kind) }
                item.iconColor = kind.markColor
                // Ten rows and on have no key of one digit.
                item.accessKey = key.count == 1 ? key.first : nil
                item.isReturnDefault = !kind.isAgent && section.machine == returnMachine
                if let refusal = section.refusal {
                    item.isEnabled = false
                    item.hint = refusal
                }
                entries.append(.item(item))
            }
        }
        return entries
    }
}
