import Foundation

/// The commit message a merge of a workspace into another branch starts with: one line, no body.
///
/// It names the branch and what its last commit did, `Merge feature/login-form: Add the login form`;
/// a branch without a commit of its own beyond the target says where it goes,
/// `Merge feature/login-form into feature/login-redirect`.
package struct ChildMergeMessage: Sendable, Hashable {
    /// The branch that goes in.
    package var branch: String
    /// The branch it goes into.
    package var target: String
    /// The subject of the branch's newest commit not in the target, `nil` when there is none.
    package var lastSubject: String?

    package init(branch: String, target: String, lastSubject: String? = nil) {
        self.branch = branch
        self.target = target
        self.lastSubject = lastSubject
    }

    /// The whole message.
    package var text: String {
        guard let subject = lastSubject?.trimmingCharacters(in: .whitespacesAndNewlines), !subject.isEmpty else {
            return "Merge \(branch) into \(target)"
        }
        return "Merge \(branch): \(subject)"
    }

    /// `Task: <task>`, `nil` without a task or with a blank one.
    package static func taskLine(_ task: String?) -> String? {
        guard let task = task?.trimmingCharacters(in: .whitespacesAndNewlines), !task.isEmpty else { return nil }
        return "Task: \(task)"
    }

    /// `message` with the task line added at its end after a blank line; unchanged without a task.
    package static func appendingTask(_ task: String?, to message: String) -> String {
        guard let line = taskLine(task) else { return message }
        return message + "\n\n" + line
    }
}
