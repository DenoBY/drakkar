#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What the backlog tools answer, the same for every agent: a machine's host answers the agents of its projects and
/// this Mac's host the agent of Scratch.
package enum BacklogToolAnswers {
    /// A task as the tools show it.
    ///
    /// - Parameters:
    ///   - task: The task.
    ///   - withBody: Adds its description, as `backlog_get` does.
    ///   - place: The tools' name of the workspace it is in progress in; `nil` for a workspace the project does not
    ///     list, which goes by its folder's name.
    /// - Returns: The task's JSON.
    package static func json(of task: BacklogTask, withBody: Bool, place: String?) -> JSONValue {
        var object: [String: JSONValue] = [
            "number": .number(Double(task.number)),
            "title": .string(task.title),
            "status": .string(BacklogMCPTools.name(of: task.status)),
        ]
        if let label = task.label { object["label"] = .string(label.rawValue) }
        if !task.projects.isEmpty { object["projects"] = .array(task.projects.map(JSONValue.string)) }
        if withBody, !task.body.isEmpty { object["body"] = .string(task.body) }
        if let commit = task.commit { object["commit"] = .string(commit) }
        switch task.link {
        case .workspace(let workspace)?:
            object["where"] = .string(place ?? URL(filePath: workspace.path).lastPathComponent)
            if let branch = workspace.branch { object["branch"] = .string(branch) }
        case .mainSession?:
            object["where"] = .string(mainName)
        case nil:
            break
        }
        return .object(object)
    }

    /// The name the main checkout goes by in Drakkar's tools.
    package static let mainName = "main"

    /// Why a project's agent that names a backlog is refused.
    package static let ownBacklogOnly =
        "You, the agent, work with this project's backlog only: leave out `\(BacklogMCPTools.backlogOfKey)`. Other "
        + "projects' backlogs are for Scratch."

    /// Why the agent of Scratch, which names no project, is refused.
    ///
    /// - Parameter projects: The projects on the window's list, in its order.
    /// - Returns: The refusal, with the names of the projects.
    package static func nameTheProject(among projects: [ListedProject]) -> String {
        "Name the project in `\(BacklogMCPTools.backlogOfKey)`: you, the agent, are in Scratch, away from projects. "
            + ListedProjects.line(of: projects)
    }

    /// Why the agent of Scratch can't put a task in progress.
    package static let notTakenInScratch =
        "You, the agent, are in Scratch and work in no project, so a task can't go in progress with you. An agent "
        + "in that project can take it."

    /// Why the agent of Scratch can't name the projects of a task in the project `name`, closed in Drakkar.
    package static func projectsUnchecked(in name: String) -> String {
        "\(name) isn't open in Drakkar, so `projects` can't be checked: leave it out."
    }

    /// The JSON of a tool's answer, keys sorted.
    package static func text(of json: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Strings, numbers, arrays and objects only: encoding cannot fail.
        return (try? encoder.encode(json)).flatMap { String(bytes: $0, encoding: .utf8) } ?? "{}"
    }

    /// One sentence for the agent on why a change was refused.
    package static func message(_ error: BacklogError) -> String {
        switch error {
        case .noTask(let number):
            "The backlog has no task #\(number); backlog_list shows the tasks."
        case .emptyTitle:
            "A task needs a title."
        case .notByHand:
            "A task goes in progress only where an agent works on it."
        case .heldByWorkspace(let workspace):
            "The task is in progress in workspace \(URL(filePath: workspace.path).lastPathComponent)"
                + (workspace.branch.map { " (branch \($0))" } ?? "")
                + ": it leaves In progress only when that workspace is merged into main (Done) or deleted (Todo)."
        case .notLoaded:
            "Drakkar is still reading the backlog. Try again in a moment."
        }
    }

    /// Why the projects a task names cannot be its projects.
    package struct ProjectsRefusal: Error, Sendable, Hashable {
        package let message: String

        package init(message: String) {
            self.message = message
        }
    }

    /// The projects `names` names, as the folder of several repositories spells them, in its order; refused in a
    /// project of one repository, or for a name the folder has no project of.
    ///
    /// - Parameters:
    ///   - names: The names the agent gave, in any case.
    ///   - known: The repositories of the folder of several, its own left out, in the folder's order; empty for a
    ///     project of one repository.
    /// - Returns: The projects, or why they cannot be the task's.
    package static func projects(_ names: [String], known: [String]) -> Result<[String], ProjectsRefusal> {
        guard !names.isEmpty else { return .success([]) }
        guard !known.isEmpty else {
            return .failure(ProjectsRefusal(message: "`projects` is only for a project of several repositories."))
        }
        var named: Set<String> = []
        for name in names {
            guard let found = known.first(where: { $0.equalsIgnoringCase(name) }) else {
                let list = WorkspaceTaskArguments.list(known)
                return .failure(ProjectsRefusal(message: "\(name) is no project here; the projects are \(list)."))
            }
            named.insert(found)
        }
        return .success(known.filter(named.contains))
    }

    /// The answer of `backlog_add`.
    package static func added(_ task: BacklogTask, place: String?) -> String {
        "Added task #\(task.number) to the top of Todo.\n" + text(of: json(of: task, withBody: false, place: place))
    }

    /// The answer of `backlog_delete`.
    package static func deleted(_ task: BacklogTask) -> String {
        "Deleted task #\(task.number) \"\(task.title)\"."
    }
}

/// What `backlog_update` changes, read before the change: the call changes all it asks for or nothing.
package struct BacklogAgentUpdate: Sendable {
    package let update: BacklogToolArguments.Update
    package let projects: [String]?
    /// Where the caller works: the task goes in progress there; `nil` in Scratch, which takes none.
    package let link: BacklogLink?
    /// The main checkout's HEAD, for Done there.
    package let head: String?

    package init(update: BacklogToolArguments.Update, projects: [String]?, link: BacklogLink?, head: String?) {
        self.update = update
        self.projects = projects
        self.link = link
        self.head = head
    }

    /// Moves the task as an agent does, then changes its title, description, label and projects.
    package func apply(to backlog: inout Backlog, at now: Date, listed: (String) -> Bool) throws(BacklogError) {
        let number = update.number
        guard let current = backlog.task(number) else { throw .noTask(number) }
        if let status = update.status, status != current.status || status == .inProgress {
            switch status {
            case .inProgress:
                guard let link else { throw .notByHand }
                try backlog.take(number, link: link, listed: listed)
            case .done: try backlog.finish(number, commit: head, listed: listed, at: now)
            case .todo: try backlog.move(number, to: .todo, listed: listed, at: now)
            }
        }
        if update.title != nil || update.body != nil {
            try backlog.edit(number, title: update.title ?? current.title, body: update.body ?? current.body)
        }
        if let label = update.label { try backlog.setLabel(label, of: number) }
        if let projects { try backlog.setProjects(projects, of: number) }
    }
}
