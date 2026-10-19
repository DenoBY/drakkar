import DrakkarCore
import Foundation

/// The words Review and the notices give agent files that were or were not carried.
package enum AgentFileWording {
    /// A sentence around a file's path, so the path can be set in mono.
    package struct Sentence: Sendable, Hashable {
        package var lead: String
        package var path: String
        package var tail: String

        package var text: String { lead + path + tail }
    }

    /// Why a file was not carried, for the strip over its diff: `Not carried: main changed the same lines
    /// of CLAUDE.md`.
    package static func notCarried(_ conflict: AgentFileConflict, base: String) -> Sentence {
        let path = conflict.path
        switch conflict.reason {
        case .bothChanged:
            return Sentence(lead: "Not carried: \(base) changed the same lines of ", path: path, tail: "")
        case .markers:
            return Sentence(lead: "Not carried: ", path: path, tail: " still has conflict markers")
        case .deletedOnOneSide, .wholeFile:
            return Sentence(lead: "Not carried: \(base) changed ", path: path, tail: " too")
        case .throughLink:
            return Sentence(lead: "Not carried: a folder on the way to ", path: path, tail: " is a link")
        case .changedMeanwhile:
            return Sentence(lead: "Not carried: ", path: path, tail: " changed while it was carried")
        case .unknown:
            return Sentence(lead: "Not carried: ", path: path, tail: " was left open by a newer Drakkar")
        }
    }

    /// The red line of a carry notice: `CLAUDE.md not carried: main changed the same lines`.
    package static func notCarriedLine(_ conflict: AgentFileConflict, base: String) -> String {
        let name = conflict.path.split(separator: "/").last.map(String.init) ?? conflict.path
        switch conflict.reason {
        case .bothChanged: return "\(name) not carried: \(base) changed the same lines"
        case .markers: return "\(name) not carried: it still has conflict markers"
        case .deletedOnOneSide, .wholeFile: return "\(name) not carried: \(base) changed it too"
        case .throughLink: return "\(name) not carried: a folder on the way to it is a link"
        case .changedMeanwhile: return "\(name) not carried: it changed while it was carried"
        case .unknown: return "\(name) not carried: a newer Drakkar left it open"
        }
    }

    /// True when Update project can bring the base's lines into the copy's file: both sides changed
    /// lines of a text file.
    package static func joinsIntoCopy(_ conflict: AgentFileConflict) -> Bool {
        conflict.reason == .bothChanged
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
