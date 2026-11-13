import DrakkarModel
import Foundation
import Testing

struct ChildMergeMessageTests {
    private func commit(_ subject: String) -> Commit {
        Commit(hash: subject, parents: [], author: "a", email: "a@b", date: Date(), subject: subject)
    }

    @Test("One line: the branch and its subject, without a body")
    func subject() {
        let message = ChildMergeMessage(
            branch: "feature/login-form",
            target: "feature/login-redirect",
            subject: "  Add the login form\n"
        )
        #expect(message.text == "Merge feature/login-form: Add the login form")
    }

    @Test("The subject is the branch's first commit's, not a later fix's; one commit gives its own")
    func firstCommit() {
        let commits = [commit("Long lines wrap"), commit("Fix the label"), commit("Add the login form")]
        let message = ChildMergeMessage(branch: "feature/login-form", target: "main", commits: commits)
        #expect(message.text == "Merge feature/login-form: Add the login form")
        let one = ChildMergeMessage(branch: "fix/crash", target: "main", commits: [commit("Fix the crash")])
        #expect(one.text == "Merge fix/crash: Fix the crash")
    }

    @Test("A branch without a commit of its own names where it goes")
    func noCommits() {
        #expect(ChildMergeMessage(branch: "fix/crash", target: "main").text == "Merge fix/crash into main")
        #expect(ChildMergeMessage(branch: "fix/crash", target: "main", commits: []).text == "Merge fix/crash into main")
        let blank = ChildMergeMessage(branch: "fix/crash", target: "main", subject: " ")
        #expect(blank.text == "Merge fix/crash into main")
    }

    @Test("An agent's title is one trimmed line of at most the limit; absent or blank keeps the default")
    func title() {
        #expect(ChildMergeMessage.title(from: nil) == .success(nil))
        #expect(ChildMergeMessage.title(from: .null) == .success(nil))
        #expect(ChildMergeMessage.title(from: "  \n") == .success(nil))
        #expect(ChildMergeMessage.title(from: "  Add the login form\n") == .success("Add the login form"))
        let limit = String(repeating: "a", count: ChildMergeMessage.titleLimit)
        #expect(ChildMergeMessage.title(from: .string(limit)) == .success(limit))
        let refused: [JSONValue] = ["One\nTwo", .string(limit + "a"), 3]
        for argument in refused {
            guard case .failure(let problem) = ChildMergeMessage.title(from: argument) else {
                Issue.record("\(argument) taken as a title")
                continue
            }
            #expect(problem.message.hasSuffix("Nothing was merged."))
        }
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
