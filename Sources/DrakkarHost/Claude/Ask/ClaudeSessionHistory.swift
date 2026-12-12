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

/// The past Claude Code sessions of a copy as text, for questions about the copy's code: one file per session that
/// ran with the copy's root as its working directory, its title and date, then the user's messages and the agent's
/// answers in order, a tool call a line; no tool's output.
///
/// It keeps a parser per transcript and reads only what a transcript gained since, so a file grows by its tail; a
/// transcript whose branch changed writes its file anew. Sessions without a terminal (the SDK, `claude -p`) stay out.
actor ClaudeSessionHistory: AgentSessionHistory {
    /// What is kept of a transcript between refreshes.
    private struct Followed {
        /// `nil` while the transcript does not tell where the session ran.
        var facts: Facts?
        var parser = TranscriptParser()
        /// How far the transcript was read.
        var offset: Int = 0
        /// The entries this run wrote to the session's file, by their hash; `nil` before it wrote the file.
        var written: [Int]?
    }

    /// The copy's root: the agents record the path they were given, which may lead through a link.
    private struct Root {
        let real: String
        let plain: String
    }

    /// What the start of a transcript tells.
    private struct Facts {
        /// Whether the session goes in the history: it ran in the copy's root and had a terminal.
        var isTaken: Bool
        var header: String
    }

    private let claude: ClaudeFolders
    private let log: DrakkarLog
    /// What is kept of each transcript, by the path of its history file.
    private var followed: [String: Followed] = [:]

    /// The name ending of a history file.
    static let fileExtension = "txt"

    init(claude: ClaudeFolders, log: DrakkarLog) {
        self.claude = claude
        self.log = log
    }

    func refresh(copy: URL, into folder: URL, excluding: Set<String>) {
        let root = Root(real: ClaudeFolders.realPath(of: copy), plain: ClaudeFolders.plainPath(of: copy))
        var transcripts: [String: URL] = [:]
        for projectFolder in claude.projectFolders(for: copy) {
            let names =
                (try? FileManager.default.contentsOfDirectory(atPath: projectFolder.path(percentEncoded: false)))
            for name in names ?? [] where name.hasSuffix(".jsonl") {
                let id = String(name.dropLast(".jsonl".count))
                guard UUID(uuidString: id) != nil, !excluding.contains(id) else { continue }
                transcripts[id] = projectFolder.appending(path: name, directoryHint: .notDirectory)
            }
        }
        for (id, transcript) in transcripts {
            let file = folder.appending(path: "\(id).\(Self.fileExtension)", directoryHint: .notDirectory)
            follow(transcript, into: file, root: root)
        }
        removeFiles(in: folder, keeping: Set(transcripts.keys))
    }

    func forget(_ folder: URL) {
        let prefix = ClaudeFolders.plainPath(of: folder) + "/"
        followed = followed.filter { !$0.key.hasPrefix(prefix) }
    }

    // MARK: - One session

    private func follow(_ transcript: URL, into file: URL, root: Root) {
        let key = file.path(percentEncoded: false)
        var session = followed[key] ?? Followed()
        defer { followed[key] = session }
        if session.facts == nil {
            session.facts = Self.facts(of: transcript, root: root)
        }
        guard let facts = session.facts else { return }
        guard facts.isTaken else {
            try? StoredFile.remove(file)
            return
        }
        guard let size = Self.size(of: transcript) else { return }
        if size < session.offset {
            // Written anew: what was read no longer holds.
            session.parser = TranscriptParser()
            session.offset = 0
        }
        if size > session.offset, let tail = Self.read(transcript, from: session.offset) {
            session.parser.append(tail)
            session.offset += tail.count
        }
        let entries = session.parser.items().compactMap { Self.entry(of: $0, root: root) }
        let hashes = entries.map(\.hashValue)
        if let written = session.written, access(key, F_OK) == 0, hashes.starts(with: written) {
            guard hashes.count > written.count else { return }
            guard append(Data(entries[written.count...].joined().utf8), to: file) else {
                session.written = nil
                return
            }
        } else {
            do throws(StoredFile.Failure) {
                try StoredFile.write(Data((facts.header + entries.joined()).utf8), to: file, mode: 0o600)
            } catch {
                log.error("Session history not written", detail: error.reason)
                session.written = nil
                return
            }
        }
        session.written = hashes
    }

    /// Adds `data` at the end of `file`.
    ///
    /// - Returns: False when it could not.
    private func append(_ data: Data, to file: URL) -> Bool {
        let descriptor = open(file.path(percentEncoded: false), O_WRONLY | O_APPEND | O_CLOEXEC)
        guard descriptor >= 0 else {
            log.error("Session history not written", detail: FileFailure.text(errno: errno))
            return false
        }
        do {
            try Descriptor(descriptor).writeAll(data)
            return true
        } catch {
            log.error("Session history not written", detail: FileFailure.text(of: error))
            return false
        }
    }

    /// Removes the history files of sessions that are not in `kept`, and forgets them.
    private func removeFiles(in folder: URL, keeping kept: Set<String>) {
        let path = folder.path(percentEncoded: false)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
        for name in names where name.hasSuffix(".\(Self.fileExtension)") {
            let id = String(name.dropLast(Self.fileExtension.count + 1))
            guard !kept.contains(id) else { continue }
            let file = folder.appending(path: name, directoryHint: .notDirectory)
            try? StoredFile.remove(file)
            followed[file.path(percentEncoded: false)] = nil
        }
    }

    // MARK: - Reading a transcript

    /// What the start of `transcript` tells; `nil` while it does not tell where the session ran.
    private static func facts(of transcript: URL, root: Root) -> Facts? {
        guard let head = read(transcript, from: 0, upTo: SessionSummaryReader.headBytes),
            let size = size(of: transcript),
            let summary = SessionSummaryReader.summary(
                head: head,
                tail: head.count < size ? Data() : nil,
                messageCount: 0,
                transcript: transcript,
                modifiedAt: Date()
            )
        else { return nil }
        let isTaken = !summary.isHeadless && ClaudeFolders.realPath(of: summary.cwd) == root.real
        let started = summary.startedAt.map { "Started \($0.formatted(.iso8601))\n" } ?? ""
        return Facts(isTaken: isTaken, header: "Session: \(summary.title)\n\(started)\n")
    }

    /// The size of `file`, `nil` when it is gone.
    private static func size(of file: URL) -> Int? {
        var info = stat()
        guard stat(file.path(percentEncoded: false), &info) == 0 else { return nil }
        return Int(info.st_size)
    }

    /// The bytes of `file` from `offset`, up to `limit` of them; `nil` when it can't be read.
    private static func read(_ file: URL, from offset: Int, upTo limit: Int? = nil) -> Data? {
        let descriptor = open(file.path(percentEncoded: false), O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let opened = Descriptor(descriptor)
        guard lseek(descriptor, off_t(offset), SEEK_SET) == off_t(offset) else { return nil }
        if let limit { return try? opened.piece(upTo: limit) }
        return try? opened.rest()
    }

    // MARK: - Text

    /// The text of `item` in a history file, ending with an empty line; `nil` for what the history leaves out.
    ///
    /// An edit reads the same before its result came as after, so a file grows only at its end. Reads and searches
    /// stay out: they fold into one item that grows with each call, and tell nothing of why.
    private static func entry(of item: TranscriptItem, root: Root) -> String? {
        switch item {
        case .prompt(let text, _, let pastes):
            let body = ([text] + pastes).filter { !$0.isEmpty }.joined(separator: "\n\n")
            return body.isEmpty ? nil : "User:\n\(body)\n\n"
        case .answer(let markdown):
            return markdown.isEmpty ? nil : "Agent:\n\(markdown)\n\n"
        case .edit(let edit):
            return "edited \(relative(edit.path, root: root))\n\n"
        case .toolCall(let call):
            return line(of: call, root: root).map { "\($0)\n\n" }
        case .attachment, .exploration, .task, .interruption, .notice, .tasks, .peerMessage, .recap:
            return nil
        }
    }

    /// A tool call as one line: the file it edits or the command it runs, else its name; `nil` for an edit that
    /// did not happen.
    private static func line(of call: ToolCall, root: Root) -> String? {
        if call.editsFile {
            guard call.state == .pending || call.state == .succeeded else { return nil }
            return "edited \(relative(call.argument, root: root))"
        }
        switch call.role {
        case .shell:
            let command = call.argument.prefix { $0 != "\n" }
            return "ran \(command.prefix(200))"
        case .question, .plan, .hiddenOutput, .fileWrite, .other:
            return "used \(call.displayName)"
        }
    }

    /// `path` from the copy's root when it is inside it, else as it is.
    private static func relative(_ path: String, root: Root) -> String {
        for spelling in [root.real, root.plain] where path.hasPrefix(spelling + "/") {
            return String(path.dropFirst(spelling.count + 1))
        }
        return path
    }
}
