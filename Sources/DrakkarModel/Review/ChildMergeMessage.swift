#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The commit message a merge of a workspace into another branch starts with: one line, no body.
///
/// It names the branch and what it did, by default its first commit's subject,
/// `Merge feature/login-form: Add the login form`; a branch without a commit of its own beyond the
/// target says where it goes, `Merge feature/login-form into feature/login-redirect`.
package struct ChildMergeMessage: Sendable, Hashable {
    /// The branch that goes in.
    package var branch: String
    /// The branch it goes into.
    package var target: String
    /// What the branch did, `nil` when it has no commit of its own beyond the target.
    package var subject: String?

    package init(branch: String, target: String, subject: String? = nil) {
        self.branch = branch
        self.target = target
        self.subject = subject
    }

    /// A message titled with the subject of the oldest of `commits`: the newest is often a follow-up
    /// fix, not what the branch is for.
    ///
    /// - Parameters:
    ///   - branch: The branch that goes in.
    ///   - target: The branch it goes into.
    ///   - commits: The branch's commits not in the target, newest first as `git log` lists them.
    package init(branch: String, target: String, commits: [Commit]) {
        self.init(branch: branch, target: target, subject: commits.last?.subject)
    }

    /// The whole message.
    package var text: String {
        guard let subject = subject?.trimming(.whitespacesAndNewlines), !subject.isEmpty else {
            return "Merge \(branch) into \(target)"
        }
        return "Merge \(branch): \(subject)"
    }

    /// The longest title an agent may give a merge, in characters.
    package static let titleLimit = 100

    /// Why an agent's title for a merge is refused.
    package struct TitleError: Error, Sendable, Hashable {
        package var message: String
    }

    /// Reads the title an agent gives a merge in place of the default subject.
    ///
    /// - Parameter argument: The tool's `title` argument.
    /// - Returns: The title trimmed, `nil` when it is absent or blank and the default stays; an error for
    ///   anything but one line of at most ``titleLimit`` characters.
    package static func title(from argument: JSONValue?) -> Result<String?, TitleError> {
        guard let argument, argument != .null else { return .success(nil) }
        guard let raw = argument.stringValue else {
            return .failure(TitleError(message: "`title` must be a string. Nothing was merged."))
        }
        let title = raw.trimming(.whitespacesAndNewlines)
        guard !title.isEmpty else { return .success(nil) }
        guard !title.contains(where: \.isNewline) else {
            return .failure(TitleError(message: "`title` must be one line. Nothing was merged."))
        }
        guard title.count <= titleLimit else {
            return .failure(
                TitleError(
                    message: "`title` has \(title.count) characters, more than \(titleLimit). Nothing was merged."
                )
            )
        }
        return .success(title)
    }

    /// `Task: <task>`, `nil` without a task or with a blank one.
    package static func taskLine(_ task: String?) -> String? {
        guard let task = task?.trimming(.whitespacesAndNewlines), !task.isEmpty else { return nil }
        return "Task: \(task)"
    }

    /// `message` with the task line added at its end after a blank line; unchanged without a task.
    package static func appendingTask(_ task: String?, to message: String) -> String {
        guard let line = taskLine(task) else { return message }
        return message + "\n\n" + line
    }

    /// The message of a squash commit: the session title (or the only commit's subject) and the commits.
    package static func squash(title: String?, commits: [Commit], branch: String) -> String {
        let subjects = commits.reversed().map(\.subject)
        let heading = title ?? (subjects.count == 1 ? subjects[0] : "Squash \(branch)")
        guard subjects.count > 1 || title != nil else { return heading }
        return heading + "\n\n" + subjects.map { "- \($0)" }.joined(separator: "\n")
    }

    /// Counts the conflict regions (`<<<<<<<` lines) of a file git wrote with conflict markers.
    package static func conflictCount(in text: String) -> Int {
        text.split(separator: "\n", omittingEmptySubsequences: false).count(where: { $0.hasPrefix("<<<<<<<") })
    }
}
