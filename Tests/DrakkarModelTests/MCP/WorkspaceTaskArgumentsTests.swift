import DrakkarModel
import Testing

@Suite("create_workspaces arguments")
struct WorkspaceTaskArgumentsTests {
    @Test("Tasks are read in order with base and type")
    func parses() throws {
        let result = WorkspaceTaskArguments.parse([
            "tasks": [
                ["task": " Build the form ", "name": "login-form", "type": "feature"],
                ["task": "Fix", "name": "refresh", "base": "@main"],
                ["task": "Docs", "name": "docs", "base": "release/1.2"],
            ]
        ])
        let tasks = try result.get()
        #expect(tasks[0] == WorkspaceTaskArguments(task: "Build the form", name: "login-form", type: "feature"))
        #expect(tasks[1].base == .main)
        #expect(tasks[2].base == .ref("release/1.2"))
        #expect(tasks[2].type == nil)
    }

    #if DEBUG
        @Test("A task may name one of the agents offered; without one it is the caller's own")
        func agent() throws {
            func parse(_ agent: JSONValue) -> Result<[WorkspaceTaskArguments], ParseError> {
                WorkspaceTaskArguments.parse(
                    ["tasks": [["task": "a", "name": "a", "agent": agent]]],
                    offered: [.claude, .fake]
                )
            }
            #expect(try parse("Fake").get().first?.agent == .fake)
            #expect(try parse(.null).get().first?.agent == nil)
            #expect(throws: ParseError.self) { try parse("codex").get() }
            #expect(
                message(of: ["tasks": [["task": "a", "name": "a", "agent": "opencode"]]])?.contains("claude") == true
            )
        }
    #endif

    @Test("Only @main and @parent are keywords: a branch named main or parent is a branch")
    func baseKeywords() throws {
        let tasks = try WorkspaceTaskArguments.parse([
            "tasks": [
                ["task": "a", "name": "a", "base": "main"],
                ["task": "b", "name": "b", "base": "parent"],
                ["task": "c", "name": "c", "base": "@Parent"],
                ["task": "d", "name": "d", "base": "@MAIN"],
            ]
        ]).get()
        #expect(tasks.map(\.base) == [.ref("main"), .ref("parent"), .parent, .main])
    }

    @Test("Missing or mistyped fields name the task and the field")
    func rejects() {
        #expect(message(of: [:])?.contains("`tasks`") == true)
        #expect(message(of: ["tasks": []])?.contains("empty") == true)
        #expect(message(of: ["tasks": [["name": "x"]]])?.hasPrefix("tasks[0].task") == true)
        #expect(message(of: ["tasks": [["task": "x", "name": " "]]])?.hasPrefix("tasks[0].name") == true)
        #expect(message(of: ["tasks": [["task": "x", "name": "y", "type": 3]]]) == "tasks[0].type must be a string.")
        #expect(
            message(of: ["tasks": [["task": "x", "name": "y", "base": " --no-checkout"]]])
                == "tasks[0].base must be a branch or commit, not an option."
        )
    }

    // MARK: - A folder of several repositories

    private static let root = ["ivroshe", "api", "web", "infra"]

    @Test("In a folder of several repositories each task names its projects, read in the folder's order, any case")
    func projects() throws {
        let tasks = try WorkspaceTaskArguments.parse(
            [
                "tasks": [
                    ["task": "a", "name": "a", "projects": ["web", "API", "web"]],
                    ["task": "b", "name": "b", "projects": ["infra"], "base": "@main"],
                    ["task": "c", "name": "c", "projects": ["ivroshe", "api"], "base": "release/1.2"],
                ]
            ],
            rootProjects: Self.root
        ).get()
        #expect(tasks[0].projects == [.init(name: "api", base: .parent), .init(name: "web", base: .parent)])
        #expect(tasks[0].base == .parent)
        #expect(tasks[1].projects == [.init(name: "infra", base: .main)])
        let release = WorkspaceTaskArguments.Base.ref("release/1.2")
        #expect(tasks[2].projects == [.init(name: "ivroshe", base: release), .init(name: "api", base: release)])
    }

    @Test("projects missing, empty, mistyped or naming no project of the folder is refused with the folder's projects")
    func projectsRejected() {
        let known = "ivroshe, api, web and infra"
        #expect(
            message(of: ["tasks": [["task": "x", "name": "y"]]], rootProjects: Self.root)
                == "tasks[0].projects is required in a project of several repositories: the projects the task "
                + "changes, of \(known)."
        )
        #expect(
            message(of: ["tasks": [["task": "x", "name": "y", "projects": []]]], rootProjects: Self.root)
                == "tasks[0].projects is empty: name at least one project the task changes, of \(known)."
        )
        #expect(
            message(of: ["tasks": [["task": "x", "name": "y", "projects": [" "]]]], rootProjects: Self.root)?
                .hasPrefix("tasks[0].projects is empty") == true
        )
        #expect(
            message(of: ["tasks": [["task": "x", "name": "y", "projects": "api"]]], rootProjects: Self.root)
                == "tasks[0].projects must be an array of project names, of \(known)."
        )
        #expect(
            message(of: ["tasks": [["task": "x", "name": "y", "projects": ["api", "docs"]]]], rootProjects: Self.root)
                == "tasks[0].projects names docs, which is no project here; the projects are \(known)."
        )
    }

    @Test("projects is refused in a single repository")
    func projectsOnlyInSeveral() {
        #expect(
            message(of: ["tasks": [["task": "x", "name": "y", "projects": ["api"]]]])
                == "tasks[0].projects is only for a project of several repositories; this is one repository."
        )
        #expect(throws: Never.self) {
            try WorkspaceTaskArguments.parse(["tasks": [["task": "x", "name": "y", "projects": nil]]]).get()
        }
    }

    @Test("add_workspace_project takes a project of the folder in any case and an optional workspace")
    func addProject() throws {
        let own = try AddWorkspaceProjectArguments.parse(["project": " Infra "], rootProjects: Self.root).get()
        #expect(own == AddWorkspaceProjectArguments(project: "infra"))
        let named = try AddWorkspaceProjectArguments.parse(
            ["project": "web", "workspace": "payments-v2"],
            rootProjects: Self.root
        ).get()
        #expect(named == AddWorkspaceProjectArguments(project: "web", workspace: "payments-v2"))
    }

    @Test("add_workspace_project without a project, naming no project of the folder or mistyped is refused")
    func addProjectRejected() {
        func message(_ arguments: [String: JSONValue]) -> String? {
            if case .failure(let error) = AddWorkspaceProjectArguments.parse(arguments, rootProjects: Self.root) {
                error.message
            } else {
                nil
            }
        }
        let known = "ivroshe, api, web and infra"
        #expect(message([:]) == "`project` is required: the project to add, of \(known).")
        #expect(
            message(["project": "docs"]) == "`project` names docs, which is no project here; the projects are \(known)."
        )
        #expect(message(["project": ["api"]]) == "`project` must be a string.")
        #expect(message(["project": "api", "workspace": 2]) == "`workspace` must be a string.")
    }

    private func message(of arguments: [String: JSONValue], rootProjects: [String]? = nil) -> String? {
        if case .failure(let error) = WorkspaceTaskArguments.parse(arguments, rootProjects: rootProjects) {
            error.message
        } else {
            nil
        }
    }
}
