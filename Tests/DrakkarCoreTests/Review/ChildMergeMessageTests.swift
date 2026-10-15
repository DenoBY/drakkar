import DrakkarCore
import Testing

struct ChildMergeMessageTests {
    @Test("An agent's workspace: title, task and where the agent worked")
    func agentWorkspace() {
        let message = ChildMergeMessage(
            branch: "feature/login-form",
            target: "feature/login-redirect",
            task: "  Build the login form\n",
            createdBy: .agent,
            parentName: "ws-3"
        )
        #expect(message.title == "Merge feature/login-form into feature/login-redirect")
        #expect(message.body == ["Task: Build the login form", "Created by claude in ws-3 via Drakkar"])
        #expect(
            message.text
                == "Merge feature/login-form into feature/login-redirect\n\n"
                + "Task: Build the login form\n\nCreated by claude in ws-3 via Drakkar"
        )
    }

    @Test("The user's workspace names no creator; without a task the message is the title alone")
    func userWorkspace() {
        let withTask = ChildMergeMessage(branch: "fix/crash", target: "main", task: "Fix it", parentName: "ws-1")
        #expect(withTask.text == "Merge fix/crash into main\n\nTask: Fix it")
        let bare = ChildMergeMessage(branch: "fix/crash", target: "main", task: " ")
        #expect(bare.body.isEmpty)
        #expect(bare.text == "Merge fix/crash into main")
        let agentWithoutPlace = ChildMergeMessage(branch: "a", target: "b", createdBy: .agent)
        #expect(agentWithoutPlace.text == "Merge a into b")
    }

    @Test("A squash message ends with the task line")
    func appendingTask() {
        #expect(ChildMergeMessage.appendingTask("Do it", to: "Squash x") == "Squash x\n\nTask: Do it")
        #expect(ChildMergeMessage.appendingTask(nil, to: "Squash x") == "Squash x")
        #expect(ChildMergeMessage.appendingTask("", to: "Squash x") == "Squash x")
    }

    @Test("A branch without its type")
    func withoutType() {
        #expect(BranchName.withoutType("feature/login-redirect") == "login-redirect")
        #expect(BranchName.withoutType("fix/a/b") == "a/b")
        #expect(BranchName.withoutType("main") == "main")
        #expect(BranchName.withoutType("odd/") == "odd/")
    }
}
