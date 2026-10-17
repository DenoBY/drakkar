import DrakkarCore
import Testing

@Suite("create_workspaces arguments")
struct WorkspaceTaskArgumentsTests {
    @Test("Tasks are read in order with base, also_in and repos")
    func parses() throws {
        let result = WorkspaceTaskArguments.parse([
            "tasks": [
                ["task": " Build the form ", "name": "login-form", "type": "feature"],
                ["task": "Fix", "name": "refresh", "base": "@main", "also_in": "frontend", "repos": ["backend"]],
                ["task": "Docs", "name": "docs", "base": "release/1.2"],
            ]
        ])
        let tasks = try result.get()
        #expect(tasks[0] == WorkspaceTaskArguments(task: "Build the form", name: "login-form", type: "feature"))
        #expect(tasks[1].base == .main)
        #expect(tasks[1].alsoIn == "frontend")
        #expect(tasks[1].repos == ["backend"])
        #expect(tasks[2].base == .ref("release/1.2"))
        #expect(tasks[2].type == nil)
    }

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
        #expect(
            message(of: ["tasks": [["task": "x", "name": "y", "repos": "a"]]])?.hasPrefix("tasks[0].repos") == true
        )
    }

    private func message(of arguments: [String: LSPAny]) -> String? {
        if case .failure(let error) = WorkspaceTaskArguments.parse(arguments) { error.message } else { nil }
    }
}
