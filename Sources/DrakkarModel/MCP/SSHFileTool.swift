#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The file tools of an SSH connection, `download` and `upload`, as every machine serves them beside `exec`.
///
/// A file goes over the same `ssh` as a command: `cat` on the host, the local file its stdout or its stdin, so none of
/// it is held in memory. The destination changes only once the whole file is there: a download goes to a part file
/// beside it and is renamed into place, an upload the same way on the host. Local paths stay in the caller's
/// ``SSHLocalFolders``.
package enum SSHFileTool {
    /// The tool that copies a file from the host.
    package static let downloadName = "download"
    /// The tool that copies a file to the host.
    package static let uploadName = "upload"
    /// Both names.
    package static let names = [downloadName, uploadName]

    /// Which way a file goes.
    package enum Direction: Sendable, Hashable {
        case download
        case upload
    }

    /// A copy the agent asked for, its local path allowed.
    package struct Transfer: Sendable, Hashable {
        package var direction: Direction
        /// The path on the host as the agent gave it: relative to the home folder there, `~/` too.
        package var remotePath: String
        /// The local file's whole path, its folders' links resolved.
        package var localPath: String
        /// The folders, links resolved, the local file must still be in when the machine opens it.
        package var roots: [String]
        /// The time the copy may take.
        package var timeout: Duration

        package init(direction: Direction, remotePath: String, localPath: String, roots: [String], timeout: Duration) {
            self.direction = direction
            self.remotePath = remotePath
            self.localPath = localPath
            self.roots = roots
            self.timeout = timeout
        }

        /// The command for the host: `cat` of the file, or into a part file renamed over it, with the file's mode,
        /// once all of `size` bytes are there.
        ///
        /// - Parameters:
        ///   - size: The local file's size, for an upload.
        ///   - part: What tells the part file apart from others.
        /// - Returns: One text for the remote shell.
        package func command(size: Int, part: String) -> String {
            let target = SSHFileTool.remoteWord(remotePath)
            switch direction {
            case .download:
                return "sh -c " + ShellQuote.word("exec cat -- \(target)")
            case .upload:
                // A folder would take the part file inside it: `mv` has no portable way to refuse one.
                let script = [
                    "[ -d \(target) ] && { echo \(ShellQuote.word("upload: \(remotePath) is a folder")) >&2; exit 1; }",
                    "p=\(target)\(SSHFileTool.partSuffix)\(part)",
                    "trap 'rm -f -- \"$p\"; exit 1' HUP INT TERM PIPE",
                    "cat > \"$p\" || { s=$?; rm -f -- \"$p\"; exit $s; }",
                    // A connection that broke ends `cat` as if the file were whole.
                    "[ $(wc -c < \"$p\") -eq \(size) ] || "
                        + "{ rm -f -- \"$p\"; echo 'upload: the file came incomplete' >&2; exit 1; }",
                    // GNU's chmod copies a mode, BSD's stat reads one; a host with neither keeps the new file's.
                    "[ -e \(target) ] && { chmod --reference=\(target) \"$p\" || { "
                        + "m=$(stat -c %a \(target) || stat -f %Lp \(target)) && chmod \"$m\" \"$p\"; }; } 2>/dev/null",
                    "mv -f -- \"$p\" \(target) || { s=$?; rm -f -- \"$p\"; exit $s; }",
                ]
                return "sh -c " + ShellQuote.word(script.joined(separator: "\n"))
            }
        }
    }

    /// What a copy that ran gave: what `ssh` printed and its status, and the bytes copied when it succeeded.
    package struct Copied: Sendable, Hashable {
        /// The status and stderr of `ssh`, whose stdout went to the file.
        package var result: ProcessResult
        package var bytes: Int

        package init(result: ProcessResult, bytes: Int) {
            self.result = result
            self.bytes = bytes
        }
    }

    /// What ends the name of a part file, before what tells it apart.
    package static let partSuffix = ".drakkar-part-"

    /// Returns the name of the part file a download writes beside the file `name` until it is whole.
    package static func partName(of name: String, part: String) -> String {
        ".\(name)\(partSuffix)\(part)"
    }

    /// Returns a mark that tells one copy's part file apart from another's.
    package static func newPart() -> String {
        String(UUID().uuidString.lowercased().prefix(8))
    }

    /// Returns a path on the host as one word of the remote shell: `~/` as the home folder, everything else as is.
    package static func remoteWord(_ path: String) -> String {
        guard path == "~" || path.hasPrefix("~/") else { return ShellQuote.word(path) }
        let rest = String(path.dropFirst(2))
        return rest.isEmpty ? "\"$HOME\"" : "\"$HOME\"/\(ShellQuote.word(rest))"
    }

    /// Returns the tools `download` and `upload` of `connection`, a copy taking at most `most`.
    package static func tools(of connection: String, most: Duration) -> [MCPTool] {
        let remote: JSONValue = [
            "type": "string",
            "description": "The file's path on the host: whole, or relative to the home folder there, ~/ too.",
        ]
        let local: JSONValue = [
            "type": "string",
            "description": .string(
                "The file's path here: inside the folder you work in, where a relative path starts, or a temporary "
                    + "folder such as /tmp."
            ),
        ]
        let timeout = SSHExecTool.timeoutProperty(most: most, what: "the copy", example: "a large file")
        return [
            MCPTool(
                name: downloadName,
                description: "Copy a file from \(connection) over SSH to a local file, replacing that file.",
                inputSchema: [
                    "type": "object",
                    "properties": ["remote_path": remote, "local_path": local, "timeout_seconds": timeout],
                    "required": ["remote_path", "local_path"],
                ]
            ),
            MCPTool(
                name: uploadName,
                description: "Copy a local file to \(connection) over SSH, replacing the file there: this changes "
                    + "files on the host.",
                inputSchema: [
                    "type": "object",
                    "properties": ["local_path": local, "remote_path": remote, "timeout_seconds": timeout],
                    "required": ["local_path", "remote_path"],
                ]
            ),
        ]
    }

    /// Reads the arguments of `download` or `upload`: the two paths and the time, at most `most`.
    ///
    /// - Parameters:
    ///   - tool: The tool's name.
    ///   - arguments: Its arguments.
    ///   - most: The most time a copy may take.
    ///   - folders: The caller's local folders; `nil` refuses every copy.
    ///   - canonical: Resolves the links of an existing path on the machine, `nil` for one that is not there.
    /// - Returns: The copy, its local path allowed, or what the agent is told.
    package static func transfer(
        _ tool: String,
        in arguments: [String: JSONValue],
        most: Duration,
        folders: SSHLocalFolders?,
        canonical: (String) -> String?
    ) -> Result<Transfer, SSHExecFailure> {
        let direction: Direction
        switch tool {
        case downloadName: direction = .download
        case uploadName: direction = .upload
        default: return .failure(SSHExecFailure("There is no tool \(tool)."))
        }
        guard let remote = arguments["remote_path"]?.stringValue, !remote.isEmpty else {
            return .failure(SSHExecFailure("remote_path is required."))
        }
        guard let local = arguments["local_path"]?.stringValue, !local.isEmpty else {
            return .failure(SSHExecFailure("local_path is required."))
        }
        guard let folders else {
            return .failure(SSHExecFailure("Drakkar doesn't know your folder here, so it copies no file for you."))
        }
        let timeout: Duration
        switch SSHExecTool.timeout(in: arguments, most: most) {
        case .failure(let refusal): return .failure(refusal)
        case .success(let asked): timeout = asked
        }
        let roots = folders.roots(canonical: canonical)
        return folders.resolve(local, canonical: canonical).map {
            Transfer(direction: direction, remotePath: remote, localPath: $0, roots: roots, timeout: timeout)
        }
    }

    /// The text an agent gets from a copy: how much went where, or what `ssh` printed and its status.
    ///
    /// - Parameters:
    ///   - copied: What the copy gave.
    ///   - transfer: The copy.
    ///   - connection: The connection's name, which names the host.
    /// - Returns: The answer.
    package static func answer(to copied: Copied, of transfer: Transfer, on connection: String) -> MCPToolResult {
        let result = copied.result
        guard result.succeeded else {
            let text = result.stderrText.trimming(.whitespacesAndNewlines)
            var words = text.isEmpty ? "Exit status \(result.status)." : "\(text)\nExit status \(result.status)."
            if SSHExecTool.lostConnection(result) { words += "\n\(lostConnectionWords)" }
            return .error(words)
        }
        switch transfer.direction {
        case .download:
            return MCPToolResult(text: "Downloaded \(copied.bytes) bytes to \(transfer.localPath).")
        case .upload:
            return MCPToolResult(text: "Uploaded \(copied.bytes) bytes to \(connection):\(transfer.remotePath).")
        }
    }

    /// What the agent is told of a copy whose connection broke.
    package static let lostConnectionWords =
        "The SSH connection was lost before the file was copied; the destination was left as it was. Try again."
}

/// The local folders an SSH connection's file tools reach for one caller: its own, where a relative path starts, and
/// the machine's temporary ones.
///
/// An agent's own is the folder of its task, an automation's its `data/`. The machine resolves links: the checks here
/// read no disk.
package struct SSHLocalFolders: Sendable, Hashable {
    /// The caller's folder, a whole path.
    package var own: String
    /// The temporary folders, whole paths.
    package var temporary: [String]

    package init(own: String, temporary: [String]) {
        self.own = own
        self.temporary = temporary
    }

    /// The folder of an agent of Scratch as its window tells it, if the file tools may copy there: a whole path
    /// without `.` or `..` steps that is neither the root nor holds the home folder in it, as it is written and with
    /// its links resolved by `canonical`; the home folder itself is taken.
    ///
    /// - Parameters:
    ///   - told: The folder the window told.
    ///   - home: The home folder of the machine's user.
    ///   - canonical: Resolves the links of an existing path on the machine, `nil` for one that is not there.
    /// - Returns: The folder without a trailing slash; `nil` for one the file tools must not take as the agent's own.
    package static func scratchFolder(_ told: String, home: String, canonical: (String) -> String?) -> String? {
        let folder = PathKey.plain(told)
        guard folder.hasPrefix("/"), PathKey.lexical(folder) == folder else { return nil }
        let homes = [PathKey.plain(home)] + [canonical(home)].compactMap(\.self)
        let spellings = [folder] + [canonical(folder)].compactMap(\.self)
        let isOwn = spellings.allSatisfy { path in
            path != "/" && !homes.contains { PathKey.isStrictlyInside($0, path) }
        }
        return isOwn ? folder : nil
    }

    /// Returns the folders with their links resolved by `canonical`, as a path that stays in them reads.
    package func roots(canonical: (String) -> String?) -> [String] {
        ([own] + temporary).map { canonical($0) ?? PathKey.lexical($0) }
    }

    /// Resolves `given` among the folders: a relative path from ``own``, `..` and the links of what exists resolved
    /// before it is checked.
    ///
    /// - Parameters:
    ///   - given: The path the agent gave.
    ///   - canonical: Resolves the links of an existing path on the machine, `nil` for one that is not there.
    /// - Returns: The whole path, or why it is refused.
    package func resolve(_ given: String, canonical: (String) -> String?) -> Result<String, SSHExecFailure> {
        guard !given.hasPrefix("~") else {
            return .failure(SSHExecFailure("local_path can't start with ~: \(allowedWords)"))
        }
        let whole = PathKey.lexical(given.hasPrefix("/") ? given : "\(own)/\(given)")
        let resolved = Self.resolvingLinks(of: whole, canonical: canonical)
        guard resolved != "/", roots(canonical: canonical).contains(where: { PathKey.isWithin(resolved, $0) }) else {
            return .failure(SSHExecFailure("\(given) is outside the folders you may copy files in: \(allowedWords)"))
        }
        return .success(resolved)
    }

    /// Where the agent may copy files, in words.
    private var allowedWords: String {
        "give a path inside \(own), where a relative path starts, or in a temporary folder: "
            + "\(temporary.joined(separator: ", "))."
    }

    /// `path` with the links of its longest existing start resolved; what does not exist yet stays as it is.
    private static func resolvingLinks(of path: String, canonical: (String) -> String?) -> String {
        var parts = path.split(separator: "/").map(String.init)
        var rest: [String] = []
        while true {
            let start = "/" + parts.joined(separator: "/")
            if let resolved = canonical(start) {
                let tail = rest.reversed().joined(separator: "/")
                return rest.isEmpty ? resolved : PathKey.lexical(resolved + "/" + tail)
            }
            guard let last = parts.popLast() else { return path }
            rest.append(last)
        }
    }
}
