import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package struct InboxRow: Codable, Hashable, Sendable, Identifiable {
    package enum Kind: Codable, Hashable, Sendable {
        case report
        case question(answer: String?)
        case digest
        case failure(errorCode: String?)
        case started(InboxStartedTask.Status)
    }

    package var id: UUID
    package var automationID: UUID
    package var automationName: String
    package var agent: AgentKind
    package var projectPath: String?
    package var runID: UUID?
    package var createdAt: Date
    package var title: String
    package var kind: Kind
    package var isSeen: Bool
    package var archivedAt: Date?
    /// Whether a task of the automation is behind it, which has no run of its own to start again.
    package var isOfTask: Bool

    package init(_ item: InboxItem) {
        id = item.id
        automationID = item.automationID
        automationName = item.automationName
        agent = item.agent
        projectPath = item.projectPath
        runID = item.runID
        createdAt = item.createdAt
        title = item.title
        kind =
            switch item.kind {
            case .report: .report
            case .question(_, let answer): .question(answer: answer)
            case .digest: .digest
            case .failure(_, _, let code): .failure(errorCode: code)
            case .started(let task): .started(task.status)
            }
        isSeen = item.isSeen
        archivedAt = item.archivedAt
        isOfTask = item.taskRequest != nil
    }

    package var needsAnswer: Bool {
        archivedAt == nil && kind == .question(answer: nil)
    }
}

package enum InboxList: String, Codable, Hashable, Sendable {
    case inbox
    case archive
}

/// The place of a row in its list: the questions that wait for an answer, then the newest first.
package struct InboxPlace: Codable, Hashable, Comparable, Sendable {
    package var needsAnswer: Bool
    package var createdAt: Timestamp
    package var id: UUID

    package init(_ row: InboxRow) {
        needsAnswer = row.needsAnswer
        createdAt = Timestamp(row.createdAt)
        id = row.id
    }

    package static func < (first: InboxPlace, second: InboxPlace) -> Bool {
        if first.needsAnswer != second.needsAnswer { return first.needsAnswer }
        if first.createdAt != second.createdAt { return first.createdAt > second.createdAt }
        return first.id.uuidString < second.id.uuidString
    }
}

package struct InboxPage: Codable, Hashable, Sendable {
    package static let limit = 64

    package var rows: [InboxRow]
    /// What to ask the next page after; `nil` when this is the last.
    package var next: InboxPlace?

    package init(of items: [InboxItem], in list: InboxList, after place: InboxPlace?) {
        let left = items.filter { ($0.archivedAt != nil) == (list == .archive) }.map(InboxRow.init)
            .map { (row: $0, place: InboxPlace($0)) }
            .filter { row in place.map { $0 < row.place } ?? true }
            .sorted { $0.place < $1.place }
        rows = left.prefix(Self.limit).map(\.row)
        next = left.count > Self.limit ? left[Self.limit - 1].place : nil
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        rows = try container.decodeEach(InboxRow.self, forKey: .rows)
        next = try container.decodeIfPresent(InboxPlace.self, forKey: .next)
    }
}

package enum InboxTaker: Codable, Hashable, Sendable {
    case backlogTask(project: ProjectID, number: Int)
    /// The agent at an address, as ``BegunAgent`` names it: a workspace, or the pane of an agent.
    case agent(at: WorkspaceAddress)
}
