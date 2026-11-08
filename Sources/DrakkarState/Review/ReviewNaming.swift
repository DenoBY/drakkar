import DrakkarModel
import Foundation

/// Names Review shows or sends: the branch name on origin, the repository, messages for the agent.
package nonisolated enum ReviewNaming {
    /// The branch name on the remote from an upstream such as `origin/fix-reattach`.
    package static func remoteBranch(fromUpstream upstream: String, remote: String = "origin") -> String {
        upstream.hasPrefix(remote + "/") ? String(upstream.dropFirst(remote.count + 1)) : upstream
    }

    /// `host/owner/repo` of a remote URL.
    package static func displayName(ofRemoteURL url: String) -> String {
        var text = url
        if let scheme = text.range(of: "://") {
            text = String(text[scheme.upperBound...])
        } else if let colon = text.firstIndex(of: ":") {
            // scp-like `git@host:owner/repo`.
            text = String(text[..<colon]) + "/" + String(text[text.index(after: colon)...])
        }
        if let at = text.firstIndex(of: "@"), at < (text.firstIndex(of: "/") ?? text.endIndex) {
            text = String(text[text.index(after: at)...])
        }
        if text.hasSuffix(".git") { text.removeLast(4) }
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }

    /// The prompt that asks the agent to resolve merge conflicts inside its workspace.
    ///
    /// Git's files it resolves through a merge of the target; the synced files among `files`, which no
    /// merge or commit reaches, in the conflict markers Drakkar wrote into those in `marked` in `folder`.
    package static func resolvePrompt(
        branch: String,
        target: String,
        files: [ConflictFile],
        marked: [String],
        in folder: URL
    ) -> String {
        let code = files.filter { !$0.isAgentFile }.map(\.path)
        let synced = files.filter(\.isAgentFile).map(\.path)
        let syncedList = "the synced files " + synced.joined(separator: ", ")
        var places = code.joined(separator: ", ")
        if !synced.isEmpty { places = code.isEmpty ? syncedList : places + " and in " + syncedList }
        var lines = ["Merging \(branch) into \(target) stops on conflicts in \(places)."]
        if !code.isEmpty {
            lines.append(
                "Merge \(target) into this branch here, resolve the conflicts keeping the intent of both sides, "
                    + "run the tests, and commit the merge."
            )
        }
        let joined = synced.filter(marked.contains)
        if !joined.isEmpty {
            let paths = joined.map { WorkspaceEnvironment.path(of: folder.appending(path: $0)) }
            let then = "the user merges again from Drakkar's Review."
            lines.append(AgentFileWording.settleMarkers(target: target, paths: paths, then: then))
        }
        let unjoined = synced.filter { !marked.contains($0) }
        if !unjoined.isEmpty { lines.append(AgentFileWording.notJoinable(unjoined)) }
        return lines.joined(separator: " ")
    }

    /// Message of a squash commit: the session title (or the only commit's subject) and the commits.
    package static func squashMessage(title: String?, commits: [Commit], branch: String) -> String {
        let subjects = commits.reversed().map(\.subject)
        let heading = title ?? (subjects.count == 1 ? subjects[0] : "Squash \(branch)")
        guard subjects.count > 1 || title != nil else { return heading }
        return heading + "\n\n" + subjects.map { "- \($0)" }.joined(separator: "\n")
    }

    /// Description of a new pull request: the commits as a list, oldest first.
    package static func pullRequestBody(commits: [Commit]) -> String {
        commits.reversed().map { "- \($0.subject)" }.joined(separator: "\n")
    }

    /// Counts conflict regions (`<<<<<<<` lines) in a file git wrote with conflict markers.
    package static func conflictCount(in text: String) -> Int {
        text.components(separatedBy: "\n").count(where: { $0.hasPrefix("<<<<<<<") })
    }

    /// The tooltip of a deleted file in a changed-files list: `Deleted · 12 lines`; a binary file has
    /// no lines to count.
    package static func deletedHint(lines: Int?) -> String {
        guard let lines else { return "Deleted" }
        return "Deleted · " + plural(lines, "line", "lines")
    }

    /// `1 commit`, `2 commits`.
    package static func plural(_ count: Int, _ one: String, _ many: String) -> String {
        "\(count) \(count == 1 ? one : many)"
    }
}
