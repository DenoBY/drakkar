import AppKit
import DrakkarCore

/// The menu of a Machine filter chip: every machine, then each one that holds something, with its count.
enum MachineFilterMenu {
    static let width = Scale.length(240)

    /// `✓ All machines  22`, `This Mac  12`, `dev-1  7`, `home-server  3 · offline`.
    @MainActor
    static func entries(
        _ choices: [MachineFilterChoice],
        selected: String?,
        allTitle: String,
        pick: @escaping (String?) -> Void
    ) -> [MenuEntry] {
        var all = MenuItem(allTitle) { pick(nil) }
        all.note = "\(choices.reduce(0) { $0 + $1.count })"
        all.tick = selected == nil
        let machines: [MenuEntry] = choices.map { choice in
            var item = MenuItem(choice.machine.name, icon: choice.machine.icon) { pick(choice.machine.name) }
            item.iconColor = Theme.Color.textMuted
            item.note = choice.detail
            item.tick = selected == choice.machine.name
            if !choice.machine.health.isReachable { item.titleColor = Theme.Color.textMuted }
            return .item(item)
        }
        return [.item(all), .divider] + machines
    }
}

extension MachineMarks {
    /// The filter's value for a chip: the machine's name, `nil` for every machine.
    func filter(_ key: MachineFilterKey) -> String? {
        filters[key]
    }

    /// Filters the list `key` by `machine`, every machine for `nil`.
    func setFilter(_ key: MachineFilterKey, to machine: String?) {
        filters[key] = machine
    }
}
