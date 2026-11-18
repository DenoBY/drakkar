import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension DiskFiles {
    package func search(
        _ request: TextSearchRequest,
        in root: URL,
        isRepository: Bool,
        limit: Int
    ) async throws -> [GrepLine] {
        // Outside a repository git greps the folder's files with --no-index; in one, ignored files too.
        var arguments =
            GitParser.grepArguments + (isRepository ? ["--untracked", "--no-exclude-standard"] : ["--no-index"])
        if !request.matchCase { arguments.append("-i") }
        if request.wholeWords { arguments.append("-w") }
        if request.isRegex {
            arguments.append("-P")
        } else {
            arguments.append("-F")
        }
        arguments += ["-e", request.pattern, "--"]
        arguments += Self.pathspecs(folder: request.folder, mask: request.mask)
        arguments += request.leftOut.map { ":(exclude,top,literal)\($0)" }
        if !request.includesExcluded { arguments += Self.noiseExclusions }
        var result = try await runGrep(arguments, in: root, limit: limit)
        if result.status > 1, request.isRegex, result.stderrText.contains("PCRE") {
            // A git built without PCRE: extended regular expressions cover the common cases.
            arguments[arguments.firstIndex(of: "-P") ?? 0] = "-E"
            result = try await runGrep(arguments, in: root, limit: limit)
        }
        // Status 1 means nothing matched; above it git failed.
        guard result.status <= 1 else {
            throw ProjectFilesError.searchFailed(Self.firstLine(result.stderrText))
        }
        return Array(GitParser.grep(result.stdoutText).prefix(limit))
    }

    /// Pathspecs for a folder and a file mask: `daemon/*.py` style globs with git's `:(glob)` magic.
    static func pathspecs(folder: String?, mask: String?) -> [String] {
        let folder = folder.map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 }.flatMap { $0.isEmpty ? nil : $0 }
        switch (folder, mask) {
        case (nil, nil): return []
        case (let folder?, nil): return [":(top,literal)\(folder)"]
        case (nil, let mask?): return [":(top,glob)**/\(mask)"]
        case (let folder?, let mask?): return [":(top,glob)\(escapingGlob(folder))/**/\(mask)"]
        }
    }

    /// Pathspecs that leave out of a search the excluded folders, whatever their case, and the generated and service
    /// files of ``SearchFileTable``: lock files, minified files, source maps, logs, Laravel's caches and build.
    static let noiseExclusions: [String] =
        NoisePaths.excludedAnywhere.sorted().map { ":(exclude,top,glob,icase)**/\($0)/**" }
        + NoisePaths.rootOnly.sorted().map { ":(exclude,top,glob,icase)\($0)/**" }
        + SearchFileTable.generatedRootFolders.map { ":(exclude,top,literal)\($0)" }
        + (SearchFileTable.generatedGlobs + SearchFileTable.lockFiles.sorted().map(escapingGlob))
        .map { ":(exclude,top,glob)**/\($0)" }

    /// A folder name inside a glob pathspec: `*`, `?`, `[` and `\` match themselves.
    static func escapingGlob(_ text: String) -> String {
        var escaped = ""
        for character in text {
            if "*?[]\\".contains(character) { escaped.append("\\") }
            escaped.append(character)
        }
        return escaped
    }

    /// Runs `git grep` and stops reading once `limit` lines arrived: ending the stream
    /// terminates git, so a search for `e` in a large repository does not read it all.
    private func runGrep(_ arguments: [String], in root: URL, limit: Int) async throws -> ProcessResult {
        let request = gitRequest(arguments, in: root)
        var result = ProcessResult(status: -1)
        var lines = 0
        for try await event in runner.stream(request) {
            switch event {
            case .stdout(let data):
                result.stdout.append(data)
                lines += data.count { $0 == UInt8(ascii: "\n") }
                if lines >= limit {
                    // Enough: the whole lines so far stand, as if git had finished.
                    if let last = result.stdout.lastIndex(of: UInt8(ascii: "\n")) {
                        result.stdout = Data(result.stdout[...last])
                    }
                    result.status = 0
                    return result
                }
            case .stderr(let data):
                result.stderr.append(data)
            case .exited(let status):
                result.status = status
            }
        }
        try Task.checkCancellation()
        return result
    }
}
