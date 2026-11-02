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

    /// A project of a folder of several repositories that the task's workspace takes, and where its branch
    /// starts there: the task's base, which Drakkar resolves in each project on its own.
    package struct Project: Sendable, Hashable {
        /// The project's name as the folder's projects list it.
        package var name: String
        package var base: Base

        package init(name: String, base: Base) {
            self.name = name
            self.base = base
        }
    }

    package var task: String
    package var name: String
    package var type: String?
    package var base: Base
    /// The projects the task changes, in the order of the folder's projects; empty in a single repository.
    package var projects: [Project]
    /// The number of the backlog task the workspace is for; `nil` for none.
    package var backlogTask: Int?

    package init(
        task: String,
        name: String,
        type: String? = nil,
        base: Base = .parent,
        projects: [Project] = [],
        backlogTask: Int? = nil
    ) {
        self.task = task
        self.name = name
        self.type = type
        self.base = base
        self.projects = projects
        self.backlogTask = backlogTask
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
    /// In a folder of several repositories each task must name the projects it changes; in a single repository
    /// `projects` is refused.
    ///
    /// - Parameters:
    ///   - arguments: The call's `arguments` as the agent sent them.
    ///   - rootProjects: The names of the projects of a folder of several repositories, the root first when
    ///     it is one; `nil` in a single repository.
    /// - Returns: The tasks in order, or what is wrong with them.
    package static func parse(
        _ arguments: [String: JSONValue],
        rootProjects: [String]? = nil
    ) -> Result<[WorkspaceTaskArguments], ParseError> {
        guard let tasks = arguments["tasks"]?.arrayValue else {
            return .failure(ParseError("`tasks` must be an array with one object per task."))
        }
        guard !tasks.isEmpty else { return .failure(ParseError("`tasks` is empty: pass at least one task.")) }
        var parsed: [WorkspaceTaskArguments] = []
        for (index, entry) in tasks.enumerated() {
            switch parse(entry, place: "tasks[\(index)]", rootProjects: rootProjects) {
            case .success(let task): parsed.append(task)
            case .failure(let error): return .failure(error)
            }
        }
        return .success(parsed)
    }

    private static func parse(
        _ entry: JSONValue,
        place: String,
        rootProjects: [String]?
    ) -> Result<WorkspaceTaskArguments, ParseError> {
        guard let object = entry.objectValue else { return .failure(ParseError("\(place) must be an object.")) }
        guard let task = text(object["task"]) else {
            return .failure(ParseError("\(place).task is required: the instructions for the new agent."))
        }
        guard let name = text(object["name"]) else {
            return .failure(ParseError("\(place).name is required: a short kebab-case name such as login-form."))
        }
        for key in ["type", "base"] {
            if let value = object[key], value.stringValue == nil, !value.isNull {
                return .failure(ParseError("\(place).\(key) must be a string."))
            }
        }
        // The worktree command would read a word starting with `-` as an option, even after the path.
        if text(object["base"])?.hasPrefix("-") == true {
            return .failure(ParseError("\(place).base must be a branch or commit, not an option."))
        }
        let base = base(text(object["base"]))
        var backlogTask: Int?
        if let value = object["backlog_task"], !value.isNull {
            guard let number = value.intValue, number > 0 else {
                return .failure(ParseError("\(place).backlog_task must be a task number, 12 for task #12."))
            }
            backlogTask = number
        }
        let projects: [Project]
        switch taskProjects(of: object, from: base, place: place, rootProjects: rootProjects) {
        case .success(let named): projects = named
        case .failure(let error): return .failure(error)
        }
        return .success(
            WorkspaceTaskArguments(
                task: task,
                name: name,
                type: text(object["type"]),
                base: base,
                projects: projects,
                backlogTask: backlogTask
            )
        )
    }

    /// Reads a task's projects: required in a folder of several repositories, refused in a single repository.
    private static func taskProjects(
        of object: [String: JSONValue],
        from base: Base,
        place: String,
        rootProjects: [String]?
    ) -> Result<[Project], ParseError> {
        guard let rootProjects else {
            guard object["projects"].map({ !$0.isNull }) == true else { return .success([]) }
            return .failure(
                ParseError("\(place).projects is only for a project of several repositories; this is one repository.")
            )
        }
        return projectNames(object["projects"], place: "\(place).projects", rootProjects: rootProjects)
            .map { names in names.map { Project(name: $0, base: base) } }
    }

    /// Reads the project names of a task's `projects` against those of the folder.
    ///
    /// - Returns: The names as the folder spells them, in its order and once each; or what is wrong: none
    ///   given, a value that is no array of names, or a name the folder has no project of — each with the
    ///   folder's projects.
    private static func projectNames(
        _ value: JSONValue?,
        place: String,
        rootProjects: [String]
    ) -> Result<[String], ParseError> {
        let known = list(rootProjects)
        guard let value, !value.isNull else {
            return .failure(
                ParseError(
                    "\(place) is required in a project of several repositories: the projects the task changes, of "
                        + "\(known)."
                )
            )
        }
        guard let items = value.arrayValue, items.allSatisfy({ $0.stringValue != nil }) else {
            return .failure(ParseError("\(place) must be an array of project names, of \(known)."))
        }
        let asked = items.compactMap { text($0) }
        guard !asked.isEmpty else {
            return .failure(ParseError("\(place) is empty: name at least one project the task changes, of \(known)."))
        }
        var names: Set<String> = []
        for name in asked {
            guard let project = project(named: name, in: rootProjects) else {
                return .failure(
                    ParseError("\(place) names \(name), which is no project here; the projects are \(known).")
                )
            }
            names.insert(project)
        }
        return .success(rootProjects.filter(names.contains))
    }

    /// The project of `rootProjects` that `name` names, in any case, as the folder spells it.
    static func project(named name: String, in rootProjects: [String]) -> String? {
        rootProjects.first { $0 == name } ?? rootProjects.first { $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// Lists names as the tools' texts do: `api, web and infra`.
    package static func list(_ names: [String]) -> String {
        guard names.count > 1, let last = names.last else { return names.first ?? "none" }
        return names.dropLast().joined(separator: ", ") + " and " + last
    }

    static func text(_ value: JSONValue?) -> String? {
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
