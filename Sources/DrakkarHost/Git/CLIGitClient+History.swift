import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension CLIGitClient {
    package func log(_ query: LogQuery, in repository: URL) async throws -> [Commit] {
        GitParser.log(try await git(Self.logArguments(query), in: repository).stdoutText)
    }

    static func logArguments(_ query: LogQuery) -> [String] {
        // `log.showSignature` in the user's config would mix gpg output into the records.
        var arguments = ["log"] + GitParser.logArguments + ["--no-show-signature", "--no-color"]
        arguments += ["--max-count=\(query.limit)", "--skip=\(query.skip)"]
        if let author = query.author {
            arguments += ["--fixed-strings", "--author=\(author)"]
        }
        if let since = query.since {
            arguments.append("--since=@\(Int(since.timeIntervalSince1970))")
        }
        if let until = query.until {
            arguments.append("--until=@\(Int(until.timeIntervalSince1970))")
        }
        switch query.scope {
        case .head:
            arguments.append("HEAD")
        case .all:
            // The stash's WIP commits are not history; --exclude must come before --all.
            arguments += ["--exclude=refs/stash", "--all"]
        case .revisions(let revisions):
            arguments += revisions
        }
        // Always end with `--` so a revision named like a file is not read as a path.
        return arguments + ["--"] + query.paths.map(literal)
    }

    package func refs(in repository: URL) async throws -> [BranchRef] {
        GitParser.branchRefs(try await git(GitParser.branchRefArguments, in: repository).stdoutText)
    }

    package func fileContents(_ path: String, at revision: Revision, in repository: URL) async throws -> Data? {
        try await blob(path, at: revision, filtered: false, in: repository)
    }

    package func fileContents(_ path: String, at revision: Revision, in repository: URL, readingAtMost limit: Int)
        async throws -> Data?
    {
        let object = Self.object(path, at: revision)
        let exists = try await git(["cat-file", "-e", object], in: repository, accepting: [0, 1, 128])
        guard exists.succeeded else { return nil }
        var data = Data()
        var status: Int32 = 0
        var stderr = Data()
        do {
            // Ending the stream once enough came stops git: a large blob is never read whole.
            for try await event in runner.stream(gitRequest(["cat-file", "blob", object], in: repository)) {
                switch event {
                case .stdout(let piece):
                    data.append(piece)
                    if data.count >= limit { return Data(data.prefix(limit)) }
                case .stderr(let piece): stderr.append(piece)
                case .exited(let code): status = code
                }
            }
        } catch {
            throw Self.gitError(error, ["cat-file"])
        }
        guard status == 0 else {
            throw GitError.commandFailed(
                command: "cat-file",
                status: status,
                message: Self.tail(Self.firstLine(String(bytes: stderr, encoding: .utf8) ?? ""))
            )
        }
        return data
    }

    package func checkoutContents(_ path: String, at revision: Revision, in repository: URL) async throws -> Data? {
        try await blob(path, at: revision, filtered: true, in: repository)
    }

    /// The name git gives the blob of `path` at `revision`.
    static func object(_ path: String, at revision: Revision) -> String {
        switch revision {
        case .index: ":\(path)"
        case .ref(let ref): "\(ref):\(path)"
        case .stage(let stage): ":\(stage):\(path)"
        }
    }

    /// Reads a blob; `filtered` runs it through the path's eol and smudge filters, as a checkout does.
    private func blob(_ path: String, at revision: Revision, filtered: Bool, in repository: URL) async throws
        -> Data?
    {
        let object = Self.object(path, at: revision)
        let exists = try await git(["cat-file", "-e", object], in: repository, accepting: [0, 1, 128])
        guard exists.succeeded else { return nil }
        return try await git(["cat-file", filtered ? "--filters" : "blob", object], in: repository).stdout
    }
}
