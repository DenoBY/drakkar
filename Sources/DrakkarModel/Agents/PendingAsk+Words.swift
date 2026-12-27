#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension PendingAsk {
    package var title: String {
        switch content {
        case .permission(let permission):
            switch permission.subject {
            case .command: "\(asker) wants to run a command"
            case .edits(let edits): "\(asker) wants to edit \(edits.fileCount == 1 ? "a file" : edits.count)"
            case .text, .unknown: "\(asker) wants to use \(permission.tool)"
            }
        case .questions: "\(asker) has a question"
        case .plan: "\(asker) has a plan"
        case .unknown: "\(asker) needs you"
        }
    }

    package var question: String {
        switch content {
        case .permission(let permission):
            switch permission.subject {
            case .command: "Run a command?"
            case .edits(let edits): "Edit \(edits.onlyName ?? edits.count)?"
            case .text, .unknown: "Use \(permission.tool)?"
            }
        case .questions: "\(asker) asks"
        case .plan: "Start on this plan?"
        case .unknown: title
        }
    }

    private var asker: String {
        subagentID == nil ? agent.displayName : "\(agent.displayName)’s subagent"
    }
}

extension PendingAsk.Edits {
    fileprivate var count: String { plural(fileCount, "file") }

    fileprivate var onlyName: String? {
        fileCount == 1 ? files.first.map { URL(filePath: $0.path).lastPathComponent } : nil
    }
}
