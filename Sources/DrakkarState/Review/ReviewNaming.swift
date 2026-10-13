import DrakkarCore
import Foundation

/// Names Review shows or sends: the branch name on origin, the repository, messages for claude.
package nonisolated enum ReviewNaming {
    /// Longest branch name made from a session title; GitHub shows about this much in lists.
    private static let maximumSlug = 60

    /// A branch name made from a session title: `Fix reattach after ssh drop` → `fix-reattach-after-ssh-drop`.
    ///
    /// - Returns: `nil` when the title has no letters or digits.
    package static func branchSlug(from title: String) -> String? {
        var slug = ""
        for scalar in title.lowercased().unicodeScalars {
            if scalar.isASCII, CharacterSet.alphanumerics.contains(scalar) {
                slug.unicodeScalars.append(scalar)
            } else if !slug.isEmpty, !slug.hasSuffix("-") {
                slug.append("-")
            }
        }
        if slug.count > maximumSlug {
            slug = String(slug.prefix(maximumSlug))
        }
        while slug.hasSuffix("-") { slug.removeLast() }
        return slug.isEmpty ? nil : slug
    }

    /// The branch name on the remote from an upstream such as `origin/fix-reattach`.
    package static func remoteBranch(fromUpstream upstream: String, remote: String = "origin") -> String {
        upstream.hasPrefix(remote + "/") ? String(upstream.dropFirst(remote.count + 1)) : upstream
    }

    /// `github.com/owner/repo` of the `origin` remote in the text of `.git/config`.
    ///
    /// Takes `git@github.com:owner/repo.git`, `https://github.com/owner/repo.git` and
    /// `ssh://git@github.com/owner/repo`; `nil` without an origin.
    package static func originName(fromConfig config: String) -> String? {
        var inOrigin = false
        for raw in config.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inOrigin = line.replacingOccurrences(of: " ", with: "") == "[remote\"origin\"]"
                continue
            }
            guard inOrigin, let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
            guard key == "url" else { continue }
            return displayName(ofRemoteURL: line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces))
        }
        return nil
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

    /// The prompt that asks claude to resolve merge conflicts inside its workspace.
    package static func resolvePrompt(branch: String, target: String, paths: [String]) -> String {
        let files = paths.joined(separator: ", ")
        return
            "Merging \(branch) into \(target) stops on conflicts in \(files). "
            + "Merge \(target) into this branch here, resolve the conflicts keeping the intent of both sides, "
            + "run the tests, and commit the merge."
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

    /// `1 commit`, `2 commits`.
    package static func plural(_ count: Int, _ one: String, _ many: String) -> String {
        "\(count) \(count == 1 ? one : many)"
    }
}
