import DrakkarModel
import DrakkarState
import Foundation

/// What of Workspace settings the card draws its own way: dates as Git writes them, the options of its selects.
extension WorkspaceSettingsForm {
    /// `exit 1 · 2 min ago`, `exit 2 · yesterday 18:40`: how the teardown of a Teardown failed row ended,
    /// and when.
    static func failedTeardownLine(_ run: WorkspaceCommandRun, now: Date = Date(), calendar: Calendar = .current)
        -> String
    {
        let outcome =
            switch run.result {
            case .failed(let status): "exit \(status)"
            case .couldNotStart: "did not start"
            case .succeeded, .cancelled, .keptChanges, .notApproved: "did not finish"
            }
        let ended = run.started.addingTimeInterval(run.duration ?? 0)
        let seconds = now.timeIntervalSince(ended)
        let when: String
        if seconds < 60 {
            when = "just now"
        } else if seconds < 3600 {
            when = "\(Int(seconds / 60)) min ago"
        } else {
            // `Today 17:01` as Git writes it, in the middle of a line.
            let date = GitFormat.date(ended, now: now, calendar: calendar)
            when = date.prefix(1).lowercased() + date.dropFirst()
        }
        return "\(outcome) · \(when)"
    }

    /// When a version changed: `changed today 14:20`.
    static func changedWhen(_ date: Date) -> String {
        let when = GitFormat.date(date, now: Date(), calendar: .current)
        return "changed " + when.prefix(1).lowercased() + when.dropFirst()
    }

    /// A choice of the question of Share and of Choose: `This Mac's — changed today 14:20`.
    static func shareChoice(_ version: ShareVersion) -> String {
        let name = version.name.prefix(1).uppercased() + version.name.dropFirst() + "'s"
        return version.modified.map { "\(name) — \(changedWhen($0))" } ?? name
    }
}

extension WorkspaceSettingsSelection {
    /// The entries as the list offers them, the folder over a divider; `waits` in the colour of needs you.
    var options: [SettingsOption] {
        choices.indices.map { index in
            let mark = mark(of: index)
            return SettingsOption(
                id: String(index),
                label: choices[index].name,
                note: mark,
                noteColor: mark == "waits" ? Theme.Color.statusWaiting : nil,
                isSeparated: choices[index].kind == .folder
            )
        }
    }
}

extension WorkspaceSettingsMachine {
    var icon: Icon { isThisMac ? .mac : .server }
}

extension WorkspaceSettingsMachines {
    /// The machines as the list offers them: a machine that does not answer is grey, `offline`, and not picked.
    var options: [SettingsOption] {
        machines.indices.map { index in
            let machine = machines[index]
            let reachable = isReachable(machine.name)
            return SettingsOption(
                id: String(index),
                label: machine.name,
                note: reachable ? nil : "offline",
                noteColor: reachable ? nil : Theme.Color.textDisabled,
                isEnabled: reachable,
                icon: machine.icon
            )
        }
    }
}
