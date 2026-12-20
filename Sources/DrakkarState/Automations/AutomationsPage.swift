import DrakkarCore
import DrakkarModel
import Foundation

/// What Settings › Automations shows, worked out from what the stores hold; no state of its own.
package enum AutomationsPage {
    /// The name of the prompt in the folder.
    package static let promptFile = Automation.promptFileName
    package static let skillsPrefix = AutomationFolderEdits.skillsPrefix

    /// Whether the file at `path` in the automation's folder must stay: the prompt, or a skill's own file.
    package static func isFixedFile(_ path: String) -> Bool {
        path == promptFile || path.hasSuffix("/\(AutomationSkillFile.fileName)")
    }
    package static let dataPrefix = "data/"
    private static let scriptSuffixes = [".sh", ".py"]

    /// True for a file that runs as a command.
    package static func isScript(_ row: AutomationFileRow) -> Bool {
        row.isExecutable || scriptSuffixes.contains { row.path.lowercased().hasSuffix($0) }
    }

    /// The names of the automation's skills, in natural order.
    package static func skills(in rows: [AutomationFileRow]) -> [String] {
        let names = rows.compactMap { row -> String? in
            guard row.path.hasPrefix(skillsPrefix) else { return nil }
            let parts = row.path.dropFirst(skillsPrefix.count).split(separator: "/")
            return parts.count > 1 ? String(parts[0]) : nil
        }
        return Array(Set(names)).sorted(by: natural)
    }

    /// The files of a skill by their path in it, `SKILL.md` first.
    package static func skillFiles(_ name: String, in rows: [AutomationFileRow]) -> [AutomationFileRow] {
        let prefix = "\(skillsPrefix)\(name)/"
        return rows.filter { $0.path.hasPrefix(prefix) }
            .map { AutomationFileRow(path: String($0.path.dropFirst(prefix.count)), isExecutable: $0.isExecutable) }
            .sorted { left, right in
                if left.path == AutomationSkillFile.fileName { return true }
                if right.path == AutomationSkillFile.fileName { return false }
                return natural(left.path, right.path)
            }
    }

    /// The skill a path in the folder lies in and its path in the skill; `nil` for a path outside the skills.
    package static func skillFile(at path: String) -> (skill: String, path: String)? {
        guard path.hasPrefix(skillsPrefix) else { return nil }
        let parts = path.dropFirst(skillsPrefix.count).split(separator: "/", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        return (String(parts[0]), String(parts[1]))
    }

    /// The files a link in an automation's own file may open, by their path in the folder: its own and those of its
    /// skills.
    package static func linkableFiles(in rows: [AutomationFileRow]) -> [String] {
        ownRows(in: rows).map(\.path) + rows.map(\.path).filter { skillFile(at: $0) != nil }
    }

    /// The rows of an automation's own files in the tree, without what lies in a skill.
    package static func ownRows(in rows: [AutomationFileRow]) -> [AutomationFileRow] {
        rows.filter { !$0.path.hasPrefix(skillsPrefix) }
    }

    /// The own files of an automation as folders and files, the prompt first.
    package static func ownTree(in rows: [AutomationFileRow]) -> [FolderTreeNode] {
        FolderTreeNode.tree(of: ownRows(in: rows).map(\.path), main: promptFile)
    }

    /// The files of a skill as folders and files by their path in it, `SKILL.md` first.
    package static func skillTree(_ name: String, in rows: [AutomationFileRow]) -> [FolderTreeNode] {
        FolderTreeNode.tree(of: skillFiles(name, in: rows).map(\.path), main: AutomationSkillFile.fileName)
    }

    /// The path in the automation's folder of a path in `skill`, or of the automation's own for `nil`.
    package static func pathInFolder(_ path: String, skill: String?) -> String {
        skill.map { "\(skillsPrefix)\($0)/\(path)" } ?? path
    }

    /// Where the name of a new file goes among the rows of a tree: first in its folder, after the main file at the
    /// root.
    ///
    /// - Parameters:
    ///   - folder: The folder by its path in the tree; empty for the root.
    ///   - rows: The rows that show.
    /// - Returns: The index of the row it goes before; the end for none.
    package static func placeOfNewName(in folder: String, among rows: [FolderTreeRow]) -> Int {
        if folder.isEmpty {
            let hasMain = rows.first.map { [promptFile, AutomationSkillFile.fileName].contains($0.node.path) } == true
            return hasMain ? 1 : 0
        }
        return rows.firstIndex { $0.node.path == folder }.map { $0 + 1 } ?? 0
    }

    /// The words at the right of the row of a script `Run first` or `Run after` picks, by its path in the folder.
    package static func runNote(of path: String, automation: Automation?) -> String? {
        if path == automation?.runFirst { return "run first" }
        if path == automation?.runAfter { return "run after" }
        return nil
    }

    /// What `Run first` and `Run after` may pick: `data/` is not checked by Allow, so nothing runs from it.
    package static func runnableScripts(in rows: [AutomationFileRow]) -> [String] {
        rows.filter { isScript($0) && !$0.isData }.map(\.path)
    }

    /// Why a path typed can't be a file here, `nil` when it can.
    ///
    /// - Parameters:
    ///   - path: The path from the root of the skill or the automation, the folder it was typed from included.
    ///   - renaming: The file renamed, `nil` for a new one.
    ///   - taken: The paths the place already has.
    ///   - skill: Whether it is a file of a skill rather than of the automation.
    /// - Returns: The reason, in words for the line under the name.
    package static func fileNameProblem(_ path: String, renaming: String?, taken: [String], skill: Bool) -> String? {
        let owner = skill ? "skill" : "automation"
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        let isOdd =
            path.hasPrefix("/") || path.hasSuffix("/") || path.contains("\\")
            || parts.contains { [".", "..", ""].contains($0) }
        let isReserved = !skill && (path == Automation.fileName || path.hasPrefix(skillsPrefix))
        if isOdd || isReserved { return "“\(path)” cannot be a file of the \(owner)" }
        let isTaken = taken.contains { $0 != renaming && $0.caseInsensitiveCompare(path) == .orderedSame }
        return isTaken ? "the \(owner) already has \(path)" : nil
    }

    package static func format(_ date: Date, _ pattern: String, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }

    /// When a run went, as the Runs list shows it: `Today 08:04`, `Mon 08:03`, `Oct 26 09:00`.
    package static func runDate(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today \(format(date, "HH:mm", calendar: calendar))" }
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: date),
            to: calendar.startOfDay(for: now)
        )
        if let day = days.day, (0..<7).contains(day) { return format(date, "EEE HH:mm", calendar: calendar) }
        return format(date, "MMM d HH:mm", calendar: calendar)
    }

    /// When the next run goes: `Today 14:10`, `Tomorrow 08:00`, `Monday 09:00`, `Oct 26 09:00`.
    package static func nextDate(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today \(format(date, "HH:mm", calendar: calendar))" }
        if calendar.isDateInTomorrow(date, relativeTo: now) {
            return "Tomorrow \(format(date, "HH:mm", calendar: calendar))"
        }
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: now),
            to: calendar.startOfDay(for: date)
        )
        if let day = days.day, (0..<7).contains(day) { return format(date, "EEEE HH:mm", calendar: calendar) }
        return format(date, "MMM d HH:mm", calendar: calendar)
    }

    /// The next firing of an automation in words, `nil` when it has none.
    package static func nextRun(of automation: Automation, now: Date, calendar: Calendar = .current) -> String? {
        automation.schedule.nextFiring(after: now, calendar: calendar, timeZone: calendar.timeZone)
            .map { nextDate($0, now: now, calendar: calendar) }
    }

    /// True when `left` goes before `right`, numbers by their value and without case, as a person sorts names.
    package static func natural(_ left: String, _ right: String) -> Bool {
        left.localizedStandardCompare(right) == .orderedAscending
    }

    /// A skill's folder name from what was typed; empty when nothing of it can name a folder.
    package static func skillSlug(_ name: String) -> String {
        FlowSlug.make(from: name, taken: [], fallback: "", reserved: [])
    }
}

extension Calendar {
    /// Whether `date` is the day after the day of `now`.
    fileprivate func isDateInTomorrow(_ date: Date, relativeTo now: Date) -> Bool {
        guard let next = self.date(byAdding: .day, value: 1, to: now) else { return false }
        return isDate(date, inSameDayAs: next)
    }
}
