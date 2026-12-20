import DrakkarModel
import Foundation

extension AgentFileWording {
    /// The title of a carry's notice: `Synced files updated: 2`; `Synced files not carried: 1` when it wrote none.
    package static func carryTitle(_ notice: AgentFilesCarryNotice) -> String {
        let carry = notice.carry
        guard carry.carried.isEmpty, !carry.conflicts.isEmpty else {
            return "Synced files updated: \(carry.carried.count)"
        }
        return "Synced files not carried: \(carry.conflicts.count)"
    }

    /// `fix-reattach → main · CLAUDE.md, SKILL.md`: which way a carry went and the files it wrote.
    package static func carried(_ notice: AgentFilesCarryNotice) -> String {
        let way =
            notice.carry.direction == .toBase
            ? "\(notice.copyName) → \(notice.baseName)" : "\(notice.baseName) → \(notice.copyName)"
        let names = notice.carry.carried.map { $0.path.split(separator: "/").last.map(String.init) ?? $0.path }
        return names.isEmpty ? way : way + " · " + names.joined(separator: ", ")
    }
}
