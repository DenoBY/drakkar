import Foundation

/// One task of a `create_workspaces` call, checked for shape; names and types are normalized later.
package struct WorkspaceTaskArguments: Sendable, Hashable {
    /// Where the task's branch starts.
    package enum Base: Sendable, Hashable {
        /// The caller's branch; the default.
        case parent
        /// The main checkout's branch.
        case main
        /// A branch or commit the agent named.
        case ref(String)
    }

    package var task: String
    package var name: String
    package var type: String?
    package var base: Base
    package var alsoIn: String?
    package var repos: [String]?

    package init(
        task: String,
        name: String,
        type: String? = nil,
        base: Base = .parent,
        alsoIn: String? = nil,
        repos: [String]? = nil
    ) {
        self.task = task
        self.name = name
        self.type = type
        self.base = base
        self.alsoIn = alsoIn
        self.repos = repos
    }

    /// What is wrong with the arguments, in one sentence for the agent.
    package struct ParseError: Error, Sendable, Hashable {
        package var message: String

        init(_ message: String) {
            self.message = message
        }
    }

    /// Reads the `tasks` of a `create_workspaces` call.
    ///
    /// - Parameter arguments: The call's `arguments` as the agent sent them.
    /// - Returns: The tasks in order, or what is wrong with them.
    package static func parse(_ arguments: [String: LSPAny]) -> Result<[WorkspaceTaskArguments], ParseError> {
        guard let tasks = arguments["tasks"]?.arrayValue else {
            return .failure(ParseError("`tasks` must be an array with one object per task."))
        }
        guard !tasks.isEmpty else { return .failure(ParseError("`tasks` is empty: pass at least one task.")) }
        var parsed: [WorkspaceTaskArguments] = []
        for (index, entry) in tasks.enumerated() {
            switch parse(entry, place: "tasks[\(index)]") {
            case .success(let task): parsed.append(task)
            case .failure(let error): return .failure(error)
            }
        }
        return .success(parsed)
    }

    private static func parse(_ entry: LSPAny, place: String) -> Result<WorkspaceTaskArguments, ParseError> {
        guard let object = entry.objectValue else { return .failure(ParseError("\(place) must be an object.")) }
        guard let task = text(object["task"]) else {
            return .failure(ParseError("\(place).task is required: the instructions for the new agent."))
        }
        guard let name = text(object["name"]) else {
            return .failure(ParseError("\(place).name is required: a short kebab-case name such as login-form."))
        }
        for key in ["type", "base", "also_in"] {
            if let value = object[key], value.stringValue == nil, !value.isNull {
                return .failure(ParseError("\(place).\(key) must be a string."))
            }
        }
        var repos: [String]?
        if let value = object["repos"], !value.isNull {
            guard let items = value.arrayValue, items.allSatisfy({ $0.stringValue != nil }) else {
                return .failure(ParseError("\(place).repos must be an array of project names."))
            }
            repos = items.compactMap { text($0) }
        }
        // The worktree command would read a word starting with `-` as an option, even after the path.
        if text(object["base"])?.hasPrefix("-") == true {
            return .failure(ParseError("\(place).base must be a branch or commit, not an option."))
        }
        return .success(
            WorkspaceTaskArguments(
                task: task,
                name: name,
                type: text(object["type"]),
                base: base(text(object["base"])),
                alsoIn: text(object["also_in"]),
                repos: repos
            )
        )
    }

    private static func text(_ value: LSPAny?) -> String? {
        guard let string = value?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !string.isEmpty
        else { return nil }
        return string
    }

    /// The keyword for ``Base/parent``; `@` keeps it apart from a branch named `parent`.
    package static let parentKeyword = "@parent"
    /// The keyword for ``Base/main``; `@` keeps it apart from a branch named `main`.
    package static let mainKeyword = "@main"

    private static func base(_ value: String?) -> Base {
        guard let value else { return .parent }
        switch value.lowercased() {
        case parentKeyword: return .parent
        case mainKeyword: return .main
        default: return .ref(value)
        }
    }
}
