import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// The text of a copy's past sessions that a question's agent searches, built from Claude Code's transcripts.
@Suite("Claude session history", .hangGuard)
struct ClaudeSessionHistoryTests {
    private static let worked = "5f0c2a8e-1b7d-4c3e-9a61-0d2f4e8b7c11"
    private static let headless = "6a1d3b9f-2c8e-4d4f-8b72-1e3f5a9c8d22"
    private static let asked = "7b2e4c0a-3d9f-4e5a-9c83-2f4a6b0d9e33"

    private struct Bench {
        let temp: TempFolder
        let copy: URL
        let claude: ClaudeFolders
        let folders: AskFolders
        let history: ClaudeSessionHistory

        init() throws {
            let temp = try TempFolder()
            self.temp = temp
            copy = try temp.folder("work/sundial")
            claude = ClaudeFolders(root: try temp.folder("claude"))
            folders = AskFolders(in: try temp.folder("data"))
            history = ClaudeSessionHistory(claude: claude, log: .silent)
        }

        var root: String { ClaudeFolders.realPath(of: copy) }

        func transcript(_ id: String) -> URL {
            claude.projectFolders(for: copy)[0].appending(path: "\(id).jsonl", directoryHint: .notDirectory)
        }

        /// Adds `lines` at the end of the transcript of `id`, making it when it is not there.
        func append(_ lines: [String], to id: String) throws {
            let file = transcript(id)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if !FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
                _ = FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: nil)
            }
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(lines.map { $0 + "\n" }.joined().utf8))
        }

        func refresh(excluding: Set<String> = []) async throws -> URL {
            let folder = try folders.makeHistory(of: copy)
            await history.refresh(copy: copy, into: folder, excluding: excluding)
            return folder
        }

        func text(of id: String, in folder: URL) throws -> String {
            try String(contentsOf: folder.appending(path: "\(id).txt"), encoding: .utf8)
        }

        /// A record of the session `id`, chained after `parent`.
        func record(
            _ id: String,
            uuid: String,
            parent: String?,
            type: String,
            entrypoint: String = "cli",
            body: String
        ) -> String {
            let parentText = parent.map { #""\#($0)""# } ?? "null"
            return #"""
                {"type":"\#(type)","uuid":"\#(uuid)","parentUuid":\#(parentText),"isSidechain":false,\#
                "timestamp":"2026-10-12T14:00:00.000Z","cwd":"\#(root)","sessionId":"\#(id)",\#
                "entrypoint":"\#(entrypoint)",\#(body)}
                """#
        }

        /// A session that asks, answers, edits a file and runs a command whose output must stay out.
        func work(_ id: String, entrypoint: String = "cli") -> [String] {
            let file = "\(root)/sundial/conn.py"
            return [
                record(
                    id,
                    uuid: "u1",
                    parent: nil,
                    type: "user",
                    entrypoint: entrypoint,
                    body: #""message":{"role":"user","content":"Cache the sessions: resume needs them."}"#
                ),
                record(
                    id,
                    uuid: "a1",
                    parent: "u1",
                    type: "assistant",
                    entrypoint: entrypoint,
                    body: #"""
                        "message":{"role":"assistant","content":[{"type":"text","text":"Caching them, since \#
                        resume reads every session."},{"type":"tool_use","id":"t1","name":"Edit",\#
                        "input":{"file_path":"\#(file)","old_string":"a","new_string":"b"}}]}
                        """#
                ),
                record(
                    id,
                    uuid: "u2",
                    parent: "a1",
                    type: "user",
                    entrypoint: entrypoint,
                    body: #"""
                        "message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1",\#
                        "content":"updated"}]},"toolUseResult":{"filePath":"\#(file)","structuredPatch":\#
                        [{"oldStart":1,"oldLines":1,"newStart":1,"newLines":1,"lines":["-a","+b"]}]}
                        """#
                ),
                record(
                    id,
                    uuid: "a2",
                    parent: "u2",
                    type: "assistant",
                    entrypoint: entrypoint,
                    body: #"""
                        "message":{"role":"assistant","content":[{"type":"tool_use","id":"t2","name":"Bash",\#
                        "input":{"command":"swift test"}}]}
                        """#
                ),
                record(
                    id,
                    uuid: "u3",
                    parent: "a2",
                    type: "user",
                    entrypoint: entrypoint,
                    body: #"""
                        "message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t2",\#
                        "content":"TOOL OUTPUT 4711"}]}
                        """#
                ),
            ]
        }
    }

    private static func mode(of url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
        return try #require(attributes[.posixPermissions] as? Int)
    }

    private static func inode(of url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
        return try #require(attributes[.systemFileNumber] as? Int)
    }

    @Test("A session in the copy is its messages and answers, a line a tool call, without the tools' output")
    func messagesAndAnswers() async throws {
        let bench = try Bench()
        try bench.append(bench.work(Self.worked), to: Self.worked)
        let folder = try await bench.refresh()
        let text = try bench.text(of: Self.worked, in: folder)
        #expect(text.hasPrefix("Session: Cache the sessions: resume needs them.\nStarted 2026-10-12T14:00:00Z\n\n"))
        #expect(text.contains("User:\nCache the sessions: resume needs them.\n\n"))
        #expect(text.contains("Agent:\nCaching them, since resume reads every session.\n\n"))
        #expect(text.contains("edited sundial/conn.py\n"))
        #expect(text.contains("ran swift test\n"))
        #expect(!text.contains("TOOL OUTPUT"))
        #expect(!text.contains("updated"))
    }

    @Test("Sessions without a terminal and those of questions stay out")
    func leftOut() async throws {
        let bench = try Bench()
        try bench.append(bench.work(Self.worked), to: Self.worked)
        try bench.append(bench.work(Self.headless, entrypoint: "sdk-cli"), to: Self.headless)
        try bench.append(bench.work(Self.asked), to: Self.asked)
        let folder = try await bench.refresh(excluding: [Self.asked])
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
        #expect(names == ["\(Self.worked).txt"])
    }

    @Test("The folders are the owner's only, and so are the files")
    func permissions() async throws {
        let bench = try Bench()
        try bench.append(bench.work(Self.worked), to: Self.worked)
        let folder = try await bench.refresh()
        #expect(try Self.mode(of: bench.folders.histories) == 0o700)
        #expect(try Self.mode(of: folder) == 0o700)
        #expect(try Self.mode(of: folder.appending(path: "\(Self.worked).txt")) == 0o600)
    }

    @Test("What a transcript gains goes at the end of its file, which is not written anew")
    func tailAppended() async throws {
        let bench = try Bench()
        let work = bench.work(Self.worked)
        try bench.append(Array(work.prefix(2)), to: Self.worked)
        let folder = try await bench.refresh()
        let file = folder.appending(path: "\(Self.worked).txt")
        let first = try bench.text(of: Self.worked, in: folder)
        let inode = try Self.inode(of: file)
        #expect(first.hasSuffix("edited sundial/conn.py\n\n"), "an edit reads the same before its result")
        try bench.append(Array(work.dropFirst(2)), to: Self.worked)
        _ = try await bench.refresh()
        let second = try bench.text(of: Self.worked, in: folder)
        #expect(try Self.inode(of: file) == inode)
        #expect(second.hasPrefix(first))
        #expect(second.dropFirst(first.count) == "ran swift test\n\n")
        _ = try await bench.refresh()
        #expect(try bench.text(of: Self.worked, in: folder) == second)
    }

    @Test("The file of a session whose transcript is gone goes too")
    func goneTranscript() async throws {
        let bench = try Bench()
        try bench.append(bench.work(Self.worked), to: Self.worked)
        let folder = try await bench.refresh()
        try FileManager.default.removeItem(at: bench.transcript(Self.worked))
        _ = try await bench.refresh()
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).isEmpty)
    }
}
