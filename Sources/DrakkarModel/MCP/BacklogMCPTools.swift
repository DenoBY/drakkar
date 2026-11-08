#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The backlog tools of Drakkar's MCP server: list, read, add, update and delete the tasks of the caller's project.
///
/// The caller is the agent of a Drakkar pane, whichever agent it is; the backlog is that pane's project's,
/// kept in Drakkar, not in the repository. Taking a task links it to where the caller works: its workspace,
/// or its pane in the main checkout. A task in progress in a workspace leaves In progress only when that
/// workspace is merged into main or deleted, and cannot be deleted before. Nothing here runs git but reading the
/// caller's HEAD for Done.
package enum BacklogMCPTools {
    package static let backlogList = "backlog_list"
    package static let backlogGet = "backlog_get"
    package static let backlogAdd = "backlog_add"
    package static let backlogUpdate = "backlog_update"
    package static let backlogDelete = "backlog_delete"

    /// Every backlog tool name.
    package static let names: Set<String> = [backlogList, backlogGet, backlogAdd, backlogUpdate, backlogDelete]

    /// The argument that names the project whose backlog it is, which only the agent of Scratch has and always gives.
    package static let backlogOfKey = "backlog_of"

    /// The status values the tools take and give, by status.
    package static func name(of status: BacklogStatus) -> String {
        switch status {
        case .todo: "todo"
        case .inProgress: "in_progress"
        case .done: "done"
        }
    }

    private static let statuses = BacklogStatus.allCases.map(name(of:))
    private static let labels = BacklogLabel.allCases.map(\.rawValue)

    private static let numberProperty: JSONValue = [
        "type": "integer",
        "minimum": 1,
        "description": "The task's number, 12 for task #12.",
    ]

    private static let projectsProperty: JSONValue = [
        "type": "array",
        "items": ["type": "string"],
        "description": .string(
            "Only in a project of several repositories: the projects the task is about, by name as "
                + "workspace_info gives them."
        ),
    ]

    /// Returns the tool definitions for `tools/list`.
    ///
    /// - Parameter inScratch: Whether the caller is the agent of Scratch: it names the project, and has no place of its
    ///   own for a task to go in progress in.
    /// - Returns: The definitions.
    package static func definitions(inScratch: Bool = false) -> [MCPTool] {
        guard inScratch else { return projectDefinitions }
        return projectDefinitions.map { tool in
            var tool = tool
            tool.description = tool.description.replacing("this project's", with: "a project's")
            if tool.name == backlogUpdate {
                tool.description +=
                    " You, the agent, are in Scratch and work in no project, so you can't put a task in progress."
            }
            tool.inputSchema = namingProject(tool.inputSchema)
            return tool
        }
    }

    /// `schema` with the required argument that names the backlog's project.
    private static func namingProject(_ schema: JSONValue) -> JSONValue {
        guard var object = schema.objectValue, var properties = object["properties"]?.objectValue else { return schema }
        properties[backlogOfKey] = [
            "type": "string",
            "description": "The project whose backlog this is: its name on Drakkar's list or its folder.",
        ]
        object["properties"] = .object(properties)
        object["required"] = .array((object["required"]?.arrayValue ?? []) + [.string(backlogOfKey)])
        return .object(object)
    }

    private static var projectDefinitions: [MCPTool] {
        [
            MCPTool(
                name: backlogList,
                description: "List the tasks of this project's Drakkar backlog (its to-do list of bugs, features, "
                    + "ideas and chores): number, title, status, label, projects, and where a task in progress is "
                    + "worked on. Newest Todo first. Use to find a task, such as before taking task #12 or when "
                    + "the user asks what is in the backlog.",
                inputSchema: [
                    "type": "object",
                    "properties": [
                        "status": ["type": "string", "enum": .array(statuses.map(JSONValue.string))],
                        "label": ["type": "string", "enum": .array(labels.map(JSONValue.string))],
                        "project": [
                            "type": "string",
                            "description": "Only in a project of several repositories: tasks of this project.",
                        ],
                    ],
                    "additionalProperties": false,
                ]
            ),
            MCPTool(
                name: backlogGet,
                description: "Get one task of this project's Drakkar backlog with its description (Markdown), "
                    + "status, label, projects, where it is worked on and, once done, its commit.",
                inputSchema: [
                    "type": "object",
                    "properties": ["number": numberProperty],
                    "required": ["number"],
                    "additionalProperties": false,
                ]
            ),
            MCPTool(
                name: backlogAdd,
                description: "Add a task to this project's Drakkar backlog; it goes to the top of Todo and gets "
                    + "the next number. Use when the user asks to add something to the backlog, note a bug or an "
                    + "idea for later, or put a task on the list.",
                inputSchema: [
                    "type": "object",
                    "properties": [
                        "title": ["type": "string", "description": "One line: what is to be done or what is wrong."],
                        "body": [
                            "type": "string",
                            "description": .string(
                                "The description in Markdown: steps, context, file:line paths, what done means."
                            ),
                        ],
                        "label": ["type": "string", "enum": .array(labels.map(JSONValue.string))],
                        "projects": projectsProperty,
                    ],
                    "required": ["title"],
                    "additionalProperties": false,
                ]
            ),
            MCPTool(
                name: backlogUpdate,
                description: "Change a task of this project's Drakkar backlog. Use when the user asks you, the "
                    + "agent, to take task #12 or work on a task (status in_progress: the task is linked to where "
                    + "you work, your workspace or, in the main checkout, this session), to mark one done "
                    + "(status done; in the main checkout Drakkar records your HEAD as its commit, so commit first), "
                    + "to put one back in Todo, or to change its title, description, label or projects. A task in "
                    + "progress in a workspace leaves In progress only when that workspace is merged into main "
                    + "(Done) or deleted (Todo). Fields you leave out stay as they are.",
                inputSchema: [
                    "type": "object",
                    "properties": [
                        "number": numberProperty,
                        "status": ["type": "string", "enum": .array(statuses.map(JSONValue.string))],
                        "title": ["type": "string"],
                        "body": ["type": "string", "description": "The new description in Markdown."],
                        "label": [
                            "type": ["string", "null"],
                            "enum": .array(labels.map(JSONValue.string) + [.null]),
                            "description": "The label; null clears it.",
                        ],
                        "projects": projectsProperty,
                    ],
                    "required": ["number"],
                    "additionalProperties": false,
                ]
            ),
            MCPTool(
                name: backlogDelete,
                description: "Deletes task #N from the project's backlog. The user can undo it for 2 minutes. A task "
                    + "in progress in a workspace cannot be deleted: it leaves In progress when that workspace is "
                    + "merged into main or deleted.",
                inputSchema: [
                    "type": "object",
                    "properties": ["number": numberProperty],
                    "required": ["number"],
                    "additionalProperties": false,
                ]
            ),
        ]
    }
}

/// The arguments of a backlog tool, checked for shape.
package enum BacklogToolArguments {
    /// A change `backlog_update` asks for; `nil` fields stay as they are.
    package struct Update: Sendable, Hashable {
        package var number: Int
        package var status: BacklogStatus?
        package var title: String?
        package var body: String?
        /// The new label: `.some(nil)` clears it.
        package var label: BacklogLabel??
        package var projects: [String]?
    }

    /// What `backlog_add` asks for.
    package struct Addition: Sendable, Hashable {
        package var title: String
        package var body: String
        package var label: BacklogLabel?
        package var projects: [String]
    }

    /// The filters of `backlog_list`; `nil` takes every task.
    package struct Filter: Sendable, Hashable {
        package var status: BacklogStatus?
        package var label: BacklogLabel?
        package var project: String?

        /// True when `task` passes every filter.
        package func admits(_ task: BacklogTask) -> Bool {
            (status.map { $0 == task.status } ?? true) && (label.map { $0 == task.label } ?? true)
                && (project.map { name in task.projects.contains { $0.equalsIgnoringCase(name) } }
                    ?? true)
        }
    }

    /// Reads the task's number: `12`, or `"12"` and `"#12"` as agents write it.
    ///
    /// - Returns: The number, or what is wrong with it.
    package static func number(_ arguments: [String: JSONValue]) -> Result<Int, ParseError> {
        let value = arguments["number"]
        let number =
            value?.intValue
            ?? value?.stringValue.flatMap { Int($0.trimming(.whitespaces).trimmingPrefix("#")) }
        guard let number, number > 0 else {
            return .failure(ParseError("`number` is required: the task's number, 12 for task #12."))
        }
        return .success(number)
    }

    /// Reads the filters of `backlog_list`.
    ///
    /// - Returns: The filters, or what is wrong with them.
    package static func filter(_ arguments: [String: JSONValue]) -> Result<Filter, ParseError> {
        var filter = Filter()
        switch status(arguments["status"]) {
        case .success(let status): filter.status = status
        case .failure(let error): return .failure(error)
        }
        switch label(arguments["label"]) {
        case .success(let label): filter.label = label ?? nil
        case .failure(let error): return .failure(error)
        }
        filter.project = WorkspaceTaskArguments.text(arguments["project"])
        return .success(filter)
    }

    /// Reads the arguments of `backlog_add`.
    ///
    /// - Returns: The new task's fields, or what is wrong with them.
    package static func addition(_ arguments: [String: JSONValue]) -> Result<Addition, ParseError> {
        guard let title = WorkspaceTaskArguments.text(arguments["title"]) else {
            return .failure(ParseError("`title` is required: one line saying what is to be done."))
        }
        guard case .success(let label) = label(arguments["label"]) else {
            return .failure(labelError)
        }
        guard case .success(let projects) = projects(arguments["projects"]) else { return .failure(projectsError) }
        let body = arguments["body"]?.stringValue ?? ""
        return .success(Addition(title: title, body: body, label: label ?? nil, projects: projects ?? []))
    }

    /// Reads the arguments of `backlog_update`.
    ///
    /// - Returns: The change, or what is wrong with it.
    package static func update(_ arguments: [String: JSONValue]) -> Result<Update, ParseError> {
        let number: Int
        switch self.number(arguments) {
        case .success(let read): number = read
        case .failure(let error): return .failure(error)
        }
        var update = Update(number: number)
        switch status(arguments["status"]) {
        case .success(let status): update.status = status
        case .failure(let error): return .failure(error)
        }
        guard case .success(let label) = label(arguments["label"]) else { return .failure(labelError) }
        update.label = label
        guard case .success(let projects) = projects(arguments["projects"]) else { return .failure(projectsError) }
        update.projects = projects
        if let title = arguments["title"] {
            guard let text = title.stringValue else { return .failure(ParseError("`title` must be a string.")) }
            update.title = text
        }
        if let body = arguments["body"] {
            guard let text = body.stringValue else { return .failure(ParseError("`body` must be a string.")) }
            update.body = text
        }
        return .success(update)
    }

    private static let labelError = ParseError(
        "`label` must be one of \(WorkspaceTaskArguments.list(BacklogLabel.allCases.map(\.rawValue)))."
    )
    private static let projectsError = ParseError("`projects` must be an array of project names.")

    /// The status `value` names; `nil` when it is absent.
    private static func status(_ value: JSONValue?) -> Result<BacklogStatus?, ParseError> {
        guard let value, !value.isNull else { return .success(nil) }
        let names = BacklogStatus.allCases.map(BacklogMCPTools.name(of:))
        guard let text = value.stringValue,
            let status = BacklogStatus.allCases.first(where: { BacklogMCPTools.name(of: $0) == text.lowercased() })
        else { return .failure(ParseError("`status` must be one of \(WorkspaceTaskArguments.list(names)).")) }
        return .success(status)
    }

    /// The label `value` names: `nil` when it is absent, `.some(nil)` for `null` or an empty string.
    private static func label(_ value: JSONValue?) -> Result<BacklogLabel??, ParseError> {
        guard let value else { return .success(nil) }
        if value.isNull || value.stringValue?.isEmpty == true { return .success(.some(nil)) }
        guard let label = value.stringValue.flatMap({ BacklogLabel(rawValue: $0.lowercased()) }) else {
            return .failure(labelError)
        }
        return .success(label)
    }

    private static func projects(_ value: JSONValue?) -> Result<[String]?, ParseError> {
        guard let value, !value.isNull else { return .success(nil) }
        guard let items = value.arrayValue, items.allSatisfy({ $0.stringValue != nil }) else {
            return .failure(projectsError)
        }
        return .success(items.compactMap { WorkspaceTaskArguments.text($0) })
    }
}
