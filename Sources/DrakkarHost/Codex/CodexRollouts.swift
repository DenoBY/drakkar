import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension CodexFolders {
    private static let firstLineLimit = 1 << 20
    private static let pieceBytes = 1 << 16

    /// Codex names the file of a conversation `sessions/<year>/<month>/<day>/rollout-<time>-<id>.jsonl`.
    func rollout(ofSession id: String) -> URL? { Self.newest("-\(id).jsonl", in: sessions, depth: 3) }

    /// The folder the session started in.
    func folder(ofSession id: String) -> String? {
        guard let file = rollout(ofSession: id), let transcript = try? TranscriptFile(file) else { return nil }
        var line = Data()
        while line.count < Self.firstLineLimit {
            guard let piece = try? transcript.read(at: UInt64(line.count), count: Self.pieceBytes), !piece.isEmpty
            else {
                return nil
            }
            line.append(piece.prefix { $0 != UInt8(ascii: "\n") })
            guard piece.contains(UInt8(ascii: "\n")) else { continue }
            return (try? JSONDecoder().decode(JSONValue.self, from: line))?["payload"]?["cwd"]?.stringValue
        }
        return nil
    }

    private static func newest(_ suffix: String, in folder: URL, depth: Int) -> URL? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        guard depth > 0 else {
            return names.first { $0.hasSuffix(suffix) }.map { folder.appending(path: $0, directoryHint: .notDirectory) }
        }
        return names.sorted(by: >).lazy.compactMap {
            newest(suffix, in: folder.appending(path: $0, directoryHint: .isDirectory), depth: depth - 1)
        }.first
    }
}
