#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package typealias AutomationChangeRequest = AgentRequest<AutomationChange>

package struct AutomationChange: AgentRequestChange {
    package enum Kind: Sendable, Hashable, Codable {
        /// The automation is new: its folder is there already, holds the version `hash` and does not run.
        case add(hash: String)
        case save(AutomationEdit)
    }

    package var automation: UUID
    package var kind: Kind
    package var agentID: String?

    package init(automation: UUID, kind: Kind, agentID: String? = nil) {
        self.automation = automation
        self.kind = kind
        self.agentID = agentID
    }

    package var subject: UUID { automation }

    package var isAddition: Bool {
        if case .add = kind { true } else { false }
    }
}

/// What an agent asks to change of an automation that works, kept apart from its folder: laid over the folder as it is
/// by then, it leaves what else the user changed meanwhile.
package struct AutomationEdit: Sendable, Hashable, Codable {
    /// The fields of `automation.json` it changes, `null` for one it takes out.
    package var settings: [String: JSONValue]
    package var files: [AutomationFolderEdit]

    package init(settings: [String: JSONValue] = [:], files: [AutomationFolderEdit] = []) {
        self.settings = settings
        self.files = files
    }

    package var isEmpty: Bool { settings.isEmpty && files.isEmpty }

    package mutating func setSettings(_ wanted: Automation, over current: Automation) {
        let now = current.fields
        let then = wanted.fields
        settings = [:]
        for key in Set(now.keys).union(then.keys) where now[key] != then[key] {
            settings[key] = then[key] ?? .null
        }
    }

    package func settings(over current: Automation) -> Automation? {
        guard !settings.isEmpty else { return current }
        var fields = current.fields
        for (key, value) in settings { fields[key] = value == .null ? nil : value }
        return (try? JSONEncoder().encode(JSONValue.object(fields))).flatMap { try? Automation.parse($0) }
    }

    package mutating func add(_ later: [AutomationFolderEdit]) {
        for edit in later {
            switch edit {
            case .settings: continue
            case .write(let path, _, _): files.removeAll { $0.path == path }
            case .delete(let path): files.removeAll { $0.path.map { PathKey.isWithin($0, path) } == true }
            }
            files.append(edit)
        }
    }

    package mutating func follow(_ renames: [ConnectionRename]) {
        guard let tools = settings["tools"]?.arrayValue else { return }
        settings["tools"] = .array(
            tools.map { tool in
                tool.stringValue.map { .string(AutomationToolName.renamed($0, by: renames)) } ?? tool
            }
        )
    }
}

extension AutomationFolderEdit {
    package var path: String? {
        switch self {
        case .settings: nil
        case .write(let path, _, _), .delete(let path): path
        }
    }
}

extension Automation {
    package var fields: [String: JSONValue] {
        (try? JSONDecoder().decode(JSONValue.self, from: encoded()))?.objectValue ?? [:]
    }
}

package struct AutomationAsked: Sendable, Hashable, Codable {
    package var id: UUID
    package var author: AgentChangeAuthor
    package var agentID: String?
    package var automation: Automation
    /// What will run and which files change, against the folder as it is; against nothing for a new automation.
    package var request: AutomationAllowRequest
    package var texts: [AutomationTextChange]
    /// Why it can't run once allowed, such as a script that is missing.
    package var problem: String?

    package init(
        id: UUID,
        author: AgentChangeAuthor,
        agentID: String?,
        automation: Automation,
        request: AutomationAllowRequest,
        texts: [AutomationTextChange] = [],
        problem: String? = nil
    ) {
        self.id = id
        self.author = author
        self.agentID = agentID
        self.automation = automation
        self.request = request
        self.texts = texts
        self.problem = problem
    }

    package var isNew: Bool { request.isNewAutomation }
}

package struct AutomationTextChange: Sendable, Hashable, Codable {
    package var path: String
    package var added: [String]
    package var removed: [String]

    package init(path: String, from old: String, to new: String) {
        self.path = path
        let lines = { (text: String) in
            text.isEmpty ? [] : text.split(separator: "\n", omittingEmptySubsequences: false)
        }
        let difference = lines(new).difference(from: lines(old))
        added = difference.insertions.map(Self.text)
        removed = difference.removals.map(Self.text)
    }

    private static func text(of change: CollectionDifference<Substring>.Change) -> String {
        switch change {
        case .insert(_, let line, _), .remove(_, let line, _): String(line)
        }
    }
}

/// Something of an automation that waits for the user, told of once: by its `id` and `version`, in the logs of what the
/// window and the scheduler told.
package enum AutomationNews: Sendable, Hashable {
    /// The folder changed besides the form and Drakkar's tools.
    case changed(automation: UUID, hash: String)
    case asked(AutomationAsked)

    package var id: UUID {
        switch self {
        case .changed(let automation, _): automation
        case .asked(let asked): asked.id
        }
    }

    package var version: String {
        switch self {
        case .changed(_, let hash): hash
        case .asked: "asked"
        }
    }
}

extension AutomationEntry {
    package var news: [AutomationNews] {
        var news = asked.map { [AutomationNews.asked($0)] } ?? []
        if asked?.isNew != true, let id = automation?.id, let request = allowRequest {
            news.append(.changed(automation: id, hash: request.hash))
        }
        return news
    }
}

extension AutomationFileChange.Kind {
    package var word: String {
        switch self {
        case .added: "added"
        case .changed: "changed"
        case .removed: "removed"
        }
    }
}
