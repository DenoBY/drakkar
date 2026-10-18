import DrakkarCore
import Testing

struct ChildMergeMessageTests {
    @Test("One line: the branch and its last commit's subject, without a body")
    func lastSubject() {
        let message = ChildMergeMessage(
            branch: "feature/login-form",
            target: "feature/login-redirect",
            lastSubject: "  Add the login form\n"
        )
        #expect(message.text == "Merge feature/login-form: Add the login form")
    }

    @Test("A branch without a commit of its own names where it goes")
    func noCommits() {
        #expect(ChildMergeMessage(branch: "fix/crash", target: "main").text == "Merge fix/crash into main")
        let blank = ChildMergeMessage(branch: "fix/crash", target: "main", lastSubject: " ")
        #expect(blank.text == "Merge fix/crash into main")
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
