import Foundation

/// The commit message of a workspace merged into another branch.
///
/// The title is `Merge <branch> into <target>`; the body says what the workspace was made to do and,
/// for a workspace an agent asked for, where that agent worked:
///
/// ```
/// Merge feature/login-form into feature/login-redirect
///
/// Task: Build the login form
/// Created by claude in ws-3 via Drakkar
/// ```
package struct ChildMergeMessage: Sendable, Hashable {
    /// The branch that goes in.
    package var branch: String
    /// The branch it goes into.
    package var target: String
    /// What the workspace was made to do, as its marker keeps it.
    package var task: String?
    package var createdBy: WorkspaceCreator
    /// The workspace the creating agent worked in; the body names it only for an agent's workspace.
    package var parentName: String?

    package init(
        branch: String,
        target: String,
        task: String? = nil,
        createdBy: WorkspaceCreator = .user,
        parentName: String? = nil
    ) {
        self.branch = branch
        self.target = target
        self.task = task
        self.createdBy = createdBy
        self.parentName = parentName
    }

    package var title: String {
        "Merge \(branch) into \(target)"
    }

    /// The body lines: the task, then who made the workspace; empty when there is neither.
    package var body: [String] {
        var lines: [String] = []
        if let line = Self.taskLine(task) { lines.append(line) }
        if createdBy == .agent, let parentName, !parentName.isEmpty {
            lines.append("Created by claude in \(parentName) via Drakkar")
        }
        return lines
    }

    /// The whole message: the title, then the body after a blank line.
    package var text: String {
        let body = body
        return body.isEmpty ? title : title + "\n\n" + body.joined(separator: "\n")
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
