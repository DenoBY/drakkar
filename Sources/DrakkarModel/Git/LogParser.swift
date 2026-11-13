#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension GitParser {
    /// Pretty format whose output `log(_:)` reads: hash, parents, author, email, ISO date, refs, subject.
    package static let logFormat = "%H%x1f%P%x1f%an%x1f%ae%x1f%aI%x1f%D%x1f%s"

    /// Arguments to pass to `git log` for `log(_:)`.
    ///
    /// `--decorate=full` tells local branches with a slash (`feature/x`) from remote ones
    /// (`origin/x`); `--topo-order` keeps children before parents, which `CommitGraph` needs.
    package static let logArguments = ["-z", "--topo-order", "--decorate=full", "--format=\(logFormat)"]

    private static let fieldSeparator: Character = "\u{1F}"

    /// Parses `git log` run with `logArguments`.
    ///
    /// - Parameters:
    ///   - output: The text git printed.
    ///   - remotes: Remote names, used only when refs come without `--decorate=full`
    ///     to tell `origin/main` from a local `feature/main`.
    /// - Returns: Commits in git's order; records with a wrong field count or date are skipped.
    package static func log(_ output: String, remotes: Set<String> = []) -> [Commit] {
        nulFields(output).compactMap { record in
            let fields = record.split(separator: fieldSeparator, maxSplits: 6, omittingEmptySubsequences: false)
            guard fields.count == 7, !fields[0].isEmpty,
                let date = try? Date(String(fields[4]), strategy: .iso8601)
            else { return nil }
            return Commit(
                hash: String(fields[0]),
                parents: fields[1].split(separator: " ").map(String.init),
                author: String(fields[2]),
                email: String(fields[3]),
                date: date,
                subject: String(fields[6]),
                refs: refs(String(fields[5]), remotes: remotes)
            )
        }
    }

    /// Parses the `%D` decoration of one commit.
    ///
    /// `HEAD -> main` becomes a `.head` ref named `main`; a detached HEAD becomes a `.head`
    /// ref named `HEAD`. Symbolic remote heads (`origin/HEAD`) and refs other than
    /// branches and tags (`refs/stash`) are dropped.
    ///
    /// - Parameters:
    ///   - decoration: The `%D` text, with or without `--decorate=full`.
    ///   - remotes: Remote names for short decorations; see `log(_:remotes:)`.
    /// - Returns: The refs in git's order.
    package static func refs(_ decoration: String, remotes: Set<String> = []) -> [Ref] {
        var result: [Ref] = []
        for item in decoration.components(separatedBy: ", ") {
            var name = Substring(item.trimming(.whitespaces))
            guard !name.isEmpty else { continue }
            if name == "HEAD" {
                result.append(Ref(name: "HEAD", kind: .head))
                continue
            }
            var isHead = false
            if name.hasPrefix("HEAD -> ") {
                isHead = true
                name = name.dropFirst("HEAD -> ".count)
            }
            if let ref = ref(name, isHead: isHead, remotes: remotes) {
                result.append(ref)
            }
        }
        return result
    }

    private static func ref(_ name: Substring, isHead: Bool, remotes: Set<String>) -> Ref? {
        let branchKind: Ref.Kind = isHead ? .head : .local
        if name.hasPrefix("tag: ") {
            let tag = name.dropFirst("tag: ".count)
            return Ref(name: String(tag.trimmingPrefix("refs/tags/")), kind: .tag)
        }
        if name.hasPrefix("refs/heads/") {
            return Ref(name: String(name.dropFirst("refs/heads/".count)), kind: branchKind)
        }
        if name.hasPrefix("refs/remotes/") {
            let remote = name.dropFirst("refs/remotes/".count)
            return remote.hasSuffix("/HEAD") ? nil : Ref(name: String(remote), kind: .remote)
        }
        if name.hasPrefix("refs/") {
            return nil
        }
        if !isHead, let slash = name.firstIndex(of: "/"), remotes.contains(String(name[..<slash])) {
            return name.hasSuffix("/HEAD") ? nil : Ref(name: String(name), kind: .remote)
        }
        return Ref(name: String(name), kind: branchKind)
    }
}
