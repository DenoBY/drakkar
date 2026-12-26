/// The text Codex's `apply_patch` tool takes.
enum CodexPatch {
    private static let fileHeaders = ["*** Add File: ", "*** Update File: ", "*** Delete File: ", "*** Move to: "]

    /// The files `patch` adds, changes, deletes or moves to, each once, in its order and as it spells them.
    static func files(in patch: String) -> [String] {
        var files: [String] = []
        // By bytes: a line separator other than `\n` inside an added line must not start a header.
        for bytes in patch.utf8.split(separator: UInt8(ascii: "\n")) {
            let line = Substring(bytes)
            guard let header = fileHeaders.first(where: { line.hasPrefix($0) }) else { continue }
            let file = String(line.dropFirst(header.count)).trimming(.whitespacesAndNewlines)
            if !file.isEmpty, !files.contains(file) { files.append(file) }
        }
        return files
    }
}
