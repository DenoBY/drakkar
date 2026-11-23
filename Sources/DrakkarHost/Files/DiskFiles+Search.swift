import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

extension DiskFiles {
    package func search(
        _ request: TextSearchRequest,
        in root: URL,
        isRepository: Bool,
        limit: Int
    ) async throws -> [GrepLine] {
        guard let (options, pathspecs) = try await filesToRead(request, in: root, isRepository: isRepository) else {
            return []
        }
        var arguments = GitParser.grepArguments + options
        if !request.matchCase { arguments.append("-i") }
        if request.wholeWords { arguments.append("-w") }
        if request.isRegex {
            arguments.append("-P")
        } else {
            arguments.append("-F")
        }
        arguments += ["-e", request.pattern, "--"]
        arguments += pathspecs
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

    /// Which files `git grep` reads for the search's pass: its options, tracked and new files with or without the
    /// ignored ones or every file outside git, and the pathspecs that narrow them; `nil` when there is nothing to read.
    private func filesToRead(
        _ request: TextSearchRequest,
        in root: URL,
        isRepository: Bool
    ) async throws -> (options: [String], pathspecs: [String])? {
        let pathspecs = Self.pathspecs(folder: request.folder, mask: request.mask)
        guard isRepository else { return request.pass == .ignored ? nil : (["--no-index"], pathspecs) }
        switch request.pass {
        case .all:
            return (["--untracked", "--no-exclude-standard"], pathspecs)
        case .visible:
            return (["--untracked"], pathspecs)
        case .ignored:
            // Pathspecs never stop git walking a folder: it reads all of vendor/ to leave it out. The ignored entries
            // git lists stop at each ignored folder, so the excluded ones are dropped before git sees them. Past the
            // limit it reads the whole copy again; Find in files drops the files the first pass found.
            let listed = try await ignoredEntries(request, in: root)
            guard let ignored = Self.ignoredPathspecs(listed, for: request) else {
                return (["--untracked", "--no-exclude-standard"], pathspecs)
            }
            return ignored.isEmpty ? nil : (["--untracked", "--no-exclude-standard"], ignored)
        }
    }

    /// The ignored files and folders git lists in the search's folder, each folder once with a trailing `/`: git
    /// stops at a folder it ignores whole, so this costs no walk of vendor/ or node_modules/.
    private func ignoredEntries(_ request: TextSearchRequest, in root: URL) async throws -> [String] {
        var arguments = ["ls-files", "-z", "--others", "--ignored", "--exclude-standard", "--directory", "--"]
        let folder = Self.trimmedFolder(request.folder)
        arguments += folder.map { [":(top,literal)\($0)"] } ?? []
        arguments += request.leftOut.map { ":(exclude,top,literal)\($0)" }
        return GitParser.paths(try await git(arguments, in: root))
    }

    /// Ignored entries a search reads more than this many of are searched as one walk of the whole copy instead:
    /// each is an argument of git.
    static let ignoredPathspecLimit = 2000

    /// The pathspecs of the ignored `entries` a search reads: without the excluded folders and the generated files
    /// unless it reads them, narrowed to its folder and file mask.
    ///
    /// - Parameters:
    ///   - entries: The ignored files and folders, folders with a trailing `/`, from the copy's root.
    ///   - request: The search.
    /// - Returns: The pathspecs, empty when nothing is left to read; `nil` past ``ignoredPathspecLimit``.
    static func ignoredPathspecs(_ entries: [String], for request: TextSearchRequest) -> [String]? {
        let folder = trimmedFolder(request.folder).map { $0 + "/" }
        var pathspecs: [String] = []
        for listed in entries {
            var entry = listed
            if let folder {
                // A folder git ignores whole stands for the searched folder inside it.
                if folder.hasPrefix(entry) && entry.hasSuffix("/") {
                    entry = folder
                } else if !entry.hasPrefix(folder) {
                    continue
                }
            }
            let isFolder = entry.hasSuffix("/")
            let name = entry.split(separator: "/").last.map(String.init) ?? entry
            if NoisePaths.alwaysHidden.contains(name) { continue }
            if !request.includesExcluded, NoisePaths.isExcluded(entry) || SearchFileTable.isExcluded(entry) {
                continue
            }
            let path = isFolder ? String(entry.dropLast()) : entry
            if let mask = request.mask {
                if isFolder {
                    pathspecs.append(":(top,glob)\(escapingGlob(path))/**/\(mask)")
                } else if matches(path, mask: mask) {
                    pathspecs.append(":(top,literal)\(path)")
                }
            } else {
                pathspecs.append(":(top,literal)\(path)")
            }
        }
        return pathspecs.count > ignoredPathspecLimit ? nil : pathspecs
    }

    /// Whether `path` matches a file mask as git's `**/<mask>` does: the mask against the path's last components.
    static func matches(_ path: String, mask: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return parts.indices.contains { start in
            fnmatch(mask, parts[start...].joined(separator: "/"), FNM_PATHNAME) == 0
        }
    }

    /// The search's folder without a trailing `/`; `nil` for the whole copy.
    private static func trimmedFolder(_ folder: String?) -> String? {
        let folder = folder.map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 }
        return folder.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Pathspecs for a folder and a file mask: `daemon/*.py` style globs with git's `:(glob)` magic.
    static func pathspecs(folder: String?, mask: String?) -> [String] {
        switch (trimmedFolder(folder), mask) {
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
