import DrakkarModel
import Foundation

extension AgentFileWording {
    /// `fix-reattach → main · CLAUDE.md, SKILL.md`: which way a carry went and the files it wrote.
    package static func carried(_ notice: AgentFilesCarryNotice) -> String {
        let way =
            notice.carry.direction == .toBase
            ? "\(notice.copyName) → \(notice.baseName)" : "\(notice.baseName) → \(notice.copyName)"
        let names = notice.carry.carried.map { $0.path.split(separator: "/").last.map(String.init) ?? $0.path }
        return names.isEmpty ? way : way + " · " + names.joined(separator: ", ")
    }
}
