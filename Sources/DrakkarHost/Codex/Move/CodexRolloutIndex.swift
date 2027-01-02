import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// `rollout-<time>-<session>.jsonl`; after the user took a session back to an earlier turn, a new file
/// `rollout-<time>-<session>_<rollout>.jsonl` goes on from it.
struct CodexRolloutName: Hashable, Sendable {
    let session: String
    let rollout: String

    init?(_ fileName: String) {
        var name = fileName[...]
        for end in [".zst", ".jsonl"] where name.hasSuffix(end) { name = name.dropLast(end.count) }
        let ids = name.suffix(Self.idLength * 2 + 1).split(separator: "_").map { String($0.suffix(Self.idLength)) }
        guard name.hasPrefix("rollout-"), let last = ids.last, ids.allSatisfy({ UUID(uuidString: $0) != nil })
        else { return nil }
        session = ids[0]
        rollout = last
    }

    private static let idLength = 36
}

struct CodexRolloutIndex {
    private var bySession: [String: [URL]] = [:]
    private var byRollout: [String: URL] = [:]

    init(_ folders: CodexFolders) {
        self.init([folders.sessions, folders.archivedSessions])
    }

    init(_ roots: [URL]) {
        for root in roots {
            let paths = try? FileManager.default.subpathsOfDirectory(atPath: root.path(percentEncoded: false))
            for path in paths ?? [] {
                let file = root.appending(path: path, directoryHint: .notDirectory)
                guard let name = CodexRolloutName(file.lastPathComponent) else { continue }
                bySession[name.session, default: []].append(file)
                if byRollout[name.rollout] == nil { byRollout[name.rollout] = file }
            }
        }
    }

    var sessions: [String] { Array(bySession.keys) }

    func file(ofRollout id: String) -> URL? { byRollout[id] }

    /// Oldest first.
    func files(ofSession id: String) -> [URL] {
        (bySession[id] ?? []).sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// The files the sessions of `files` were forked from, which Codex reads the beginning of a fork in.
    func bases(of files: [URL]) -> [URL] {
        var bases: [URL] = []
        var left = files
        while let file = left.popLast() {
            guard let base = CodexFolders.firstItem(of: file)?["history_base"]?["thread_id"]?.stringValue,
                let source = byRollout[base], !files.contains(source), !bases.contains(source)
            else { continue }
            bases.append(source)
            left.append(source)
        }
        return bases
    }
}
