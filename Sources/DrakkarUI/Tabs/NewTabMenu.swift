import DrakkarModel
import DrakkarState

/// A part of the "+" menu: a place's name over its agents and Shell, which open a tab there.
struct NewTabSection {
    /// `IN WORKSPACE`, `IN YOUR BRANCH`, `IN THIS FOLDER` outside git, or for a project on a server the machine's name
    /// as Settings › Machines shows it: `This Mac`, `HardBox`; `nil` for the one place of a menu, which needs no name.
    var title: String?
    /// The workspace's name, or the branch of the main checkout, the last known one while its machine does not answer;
    /// the folder's name outside git.
    var place: String
    var icon: Icon
    /// Why the rows are grey: `HardBox is offline since 22:53`; `nil` while the machine answers.
    var refusal: String?
    /// Whether it is of the place the strip shows: ↵ opens the main agent there while its machine answers.
    var isHere: Bool
    /// The agents that can start there, the main one first.
    var agents: [AgentKind]
    var open: (AgentKind) -> Void
}

enum NewTabMenu {
    /// The rows of the "+" menu: the workspace of the tab in front, then the main checkout, or, for a project on
    /// several machines, the main checkout of each: This Mac first, then the servers as Settings › Machines lists them.
    ///
    /// The digits run on through the sections. A machine that does not answer keeps its place, its rows and digits
    /// grey and its refusal in their tooltip. ↵ opens the main agent in the first section of the place shown, or,
    /// while its machine does not answer, in the first that does.
    ///
    /// - Parameters:
    ///   - sections: The main checkouts of the project's places, in any order.
    ///   - order: The machines' names in the order of Settings › Machines, This Mac first.
    ///   - workspace: The workspace of the tab in front; `nil` in a main checkout.
    /// - Returns: The menu's entries, sections parted by dividers.
    static func entries(
        _ sections: [NewTabSection],
        order: [String],
        workspace: NewTabSection? = nil
    ) -> [MenuEntry] {
        let rank = { (section: NewTabSection) in section.title.flatMap(order.firstIndex) ?? order.count }
        let places = sections.enumerated()
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
            .map(\.element)
        let shown = [workspace].compactMap(\.self) + places
        let returnIndex =
            shown.firstIndex { $0.refusal == nil && $0.isHere } ?? shown.firstIndex { $0.refusal == nil }
        var entries: [MenuEntry] = []
        var number = 0
        for (index, section) in shown.enumerated() {
            if !entries.isEmpty { entries.append(.divider) }
            if let title = section.title {
                entries.append(.header(title.uppercased(), trailingIcon: section.icon, trailing: section.place))
            }
            for (row, kind) in (section.agents + [.shell]).enumerated() {
                number += 1
                let key = String(number)
                var item = MenuItem(kind.menuTitle, glyph: kind.mark, key: key) { section.open(kind) }
                item.iconColor = kind.markColor
                item.accessKey = key.count == 1 ? key.first : nil
                item.isReturnDefault = row == 0 && index == returnIndex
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
