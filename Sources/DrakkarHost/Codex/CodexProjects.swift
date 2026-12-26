import DrakkarModel
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The folders Codex has worked in on the host, from the first line of each conversation's file.
struct CodexProjects: Sendable {
    /// The most read of a first line, which holds the instructions of the conversation: about 20 KB of them.
    private static let lineLimit = 1 << 20
    private static let pieceBytes = 32 << 10

    private let home: CodexFolders
    private let starts = Starts()

    init(home: CodexFolders) {
        self.home = home
    }

    /// The working directories of the user's conversations, those of subagents left out.
    @concurrent
    func folders() async -> [AgentProject] {
        let known = starts.known.withLock { $0 }
        var read: [String: Start] = [:]
        var byFolder: [String: AgentProject] = [:]
        for file in Self.files(in: home.sessions, depth: 3) {
            let path = file.path(percentEncoded: false)
            guard let start = known[path] ?? Self.start(of: file) else { continue }
            read[path] = start
            guard !start.isSubagent, let written = Self.modificationDate(of: path) else { continue }
            let project = AgentProject(
                folder: URL(filePath: start.cwd, directoryHint: .isDirectory),
                agent: .codex,
                sessions: 1,
                lastActivity: written
            )
            if byFolder[start.cwd] == nil {
                byFolder[start.cwd] = project
            } else {
                byFolder[start.cwd]?.add(project)
            }
        }
        starts.known.withLock { $0 = read }
        return Array(byFolder.values)
    }

    /// The files `sessions/<year>/<month>/<day>/rollout-<time>-<id>.jsonl`, `depth` folders down in `folder`.
    private static func files(in folder: URL, depth: Int) -> [URL] {
        // No folder yet: Codex was never used here.
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        guard depth > 0 else {
            return names.filter { $0.hasPrefix("rollout-") && $0.hasSuffix(".jsonl") }.map {
                folder.appending(path: $0, directoryHint: .notDirectory)
            }
        }
        return names.filter { !$0.hasPrefix(".") }.flatMap {
            files(in: folder.appending(path: $0, directoryHint: .isDirectory), depth: depth - 1)
        }
    }

    private static func modificationDate(of path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    private static func start(of file: URL) -> Start? {
        guard let transcript = try? TranscriptFile(file) else { return nil }
        var line = Data()
        while line.count < lineLimit {
            guard let piece = try? transcript.read(at: UInt64(line.count), count: pieceBytes), !piece.isEmpty else {
                return nil
            }
            if let end = piece.firstIndex(of: UInt8(ascii: "\n")) {
                line.append(piece[..<end])
                return (try? JSONDecoder().decode(FirstLine.self, from: line)).map {
                    Start(cwd: $0.payload.cwd, isSubagent: $0.payload.source?.isSubagent ?? false)
                }
            }
            line.append(piece)
        }
        return nil
    }

    private struct Start: Sendable {
        var cwd: String
        var isSubagent: Bool
    }

    /// The first lines read before: Codex only appends to a file, and there are thousands of them.
    private final class Starts: Sendable {
        let known = Mutex<[String: Start]>([:])
    }

    private struct FirstLine: Decodable {
        var payload: Payload

        struct Payload: Decodable {
            var cwd: String
            var source: Source?
        }
    }

    /// `"cli"`, `"vscode"` or `"exec"` for the user's conversations, `{"subagent": …}` for a subagent's.
    private struct Source: Decodable {
        var isSubagent: Bool

        private enum CodingKeys: String, CodingKey {
            case subagent
        }

        init(from decoder: any Decoder) throws {
            isSubagent = (try? decoder.container(keyedBy: CodingKeys.self))?.contains(.subagent) ?? false
        }
    }
}
