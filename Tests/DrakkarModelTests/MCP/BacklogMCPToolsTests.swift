import DrakkarModel
import Foundation
import Testing

struct BacklogMCPToolsTests {
    @Test(
        "Five backlog tools, each with an object schema; the agent finds them by adding to the backlog and taking a task"
    )
    func definitions() throws {
        let tools = BacklogMCPTools.definitions()
        #expect(Set(tools.map(\.name)) == BacklogMCPTools.names)
        #expect(
            BacklogMCPTools.names == ["backlog_list", "backlog_get", "backlog_add", "backlog_update", "backlog_delete"]
        )
        for tool in tools { #expect(tool.inputSchema["type"] == "object") }
        let add = try #require(tools.first { $0.name == BacklogMCPTools.backlogAdd })
        #expect(add.description.contains("add something to the backlog"))
        #expect(add.inputSchema["required"] == ["title"])
        let update = try #require(tools.first { $0.name == BacklogMCPTools.backlogUpdate })
        #expect(update.description.contains("take task #12"))
        #expect(update.description.contains("you, the agent"))
        #expect(update.inputSchema.value(atPath: "properties.status.enum") == ["todo", "in_progress", "done"])
        #expect(update.inputSchema["required"] == ["number"])
        let delete = try #require(tools.first { $0.name == BacklogMCPTools.backlogDelete })
        #expect(delete.description.contains("The user can undo it for 2 minutes."))
        #expect(delete.inputSchema["required"] == ["number"])
    }

    @Test("A number is read from 12, \"12\" and \"#12\"; anything else is refused")
    func number() throws {
        for value: JSONValue in [12, "12", "#12", " #12 "] {
            #expect(try BacklogToolArguments.number(["number": value]).get() == 12)
        }
        for value: JSONValue in [0, -1, 1.5, "twelve", .null] {
            #expect((try? BacklogToolArguments.number(["number": value]).get()) == nil)
        }
        #expect((try? BacklogToolArguments.number([:]).get()) == nil)
    }

    @Test("backlog_add takes a title, a body, a label and projects; a missing title or an unknown label is refused")
    func addition() throws {
        let addition = try BacklogToolArguments.addition(
            ["title": " Fix it ", "body": "**why**", "label": "Bug", "projects": ["api"]]
        ).get()
        #expect(addition.title == "Fix it")
        #expect(addition.body == "**why**")
        #expect(addition.label == .bug)
        #expect(addition.projects == ["api"])
        #expect((try? BacklogToolArguments.addition(["title": " "]).get()) == nil)
        #expect((try? BacklogToolArguments.addition(["title": "T", "label": "docs"]).get()) == nil)
        #expect((try? BacklogToolArguments.addition(["title": "T", "projects": "api"]).get()) == nil)
    }

    @Test("backlog_update reads only the fields given; null clears the label")
    func update() throws {
        let update = try BacklogToolArguments.update(["number": 3, "status": "in_progress", "label": .null]).get()
        #expect(update.number == 3)
        #expect(update.status == .inProgress)
        #expect(update.label == .some(nil))
        #expect(update.title == nil)
        #expect(update.body == nil)
        #expect(update.projects == nil)
        let untouched = try BacklogToolArguments.update(["number": 3, "title": "New"]).get()
        #expect(untouched.label == nil)
        #expect(untouched.title == "New")
        #expect((try? BacklogToolArguments.update(["number": 3, "status": "doing"]).get()) == nil)
        #expect((try? BacklogToolArguments.update(["status": "done"]).get()) == nil)
    }

    @Test("backlog_list filters by status, label and project")
    func filter() throws {
        let filter = try BacklogToolArguments.filter(["status": "todo", "label": "bug", "project": "API"]).get()
        let now = Date()
        let task = BacklogTask(number: 1, title: "T", label: .bug, projects: ["api"], createdAt: now)
        #expect(filter.admits(task))
        #expect(!filter.admits(BacklogTask(number: 2, title: "T", label: .idea, projects: ["api"], createdAt: now)))
        #expect(!filter.admits(BacklogTask(number: 3, title: "T", label: .bug, createdAt: now)))
        #expect(try BacklogToolArguments.filter([:]).get().admits(BacklogTask(number: 4, title: "T", createdAt: now)))
    }

    @Test(
        "create_workspaces takes a backlog task's number, says to take the type from its label and keep the number out"
    )
    func createWorkspacesTask() throws {
        let tool = try #require(
            DrakkarMCPTools.definitions(branchTypes: BranchName.defaultTypes, agents: AgentRegistry([])).first {
                $0.name == DrakkarMCPTools.createWorkspaces
            }
        )
        #expect(tool.inputSchema.value(atPath: "properties.tasks.items.properties.backlog_task.type") == "integer")
        let description = tool.inputSchema.value(atPath: "properties.tasks.items.properties.backlog_task.description")
        #expect(description?.stringValue?.contains("bug → fix") == true)
        #expect(description?.stringValue?.contains("Keep the number out of name") == true)
        let parsed = try WorkspaceTaskArguments.parse(
            ["tasks": [["task": "Do it", "name": "git-log-keeps", "type": "fix", "backlog_task": 12]]]
        ).get()
        #expect(parsed.first?.backlogTask == 12)
        let refused = WorkspaceTaskArguments.parse(
            ["tasks": [["task": "Do it", "name": "x", "type": "fix", "backlog_task": "twelve"]]]
        )
        #expect((try? refused.get()) == nil)
    }
}
