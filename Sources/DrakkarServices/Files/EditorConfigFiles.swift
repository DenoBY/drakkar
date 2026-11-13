import DrakkarCore
import DrakkarModel
import Foundation

extension ProjectFiles {
    /// Reads what the `.editorconfig` files say about a file.
    ///
    /// Goes up from the file's folder to the first file with `root = true`, or to the root of the disk;
    /// a nearer file wins. A file that cannot be read, is not UTF-8 or is too large counts as absent.
    /// Reads every time, so an edit of `.editorconfig` counts from the next save.
    @concurrent
    package func editorConfig(for file: URL) async -> EditorConfigSettings {
        var found: [[String: String]] = []
        let path = file.path(percentEncoded: false) as NSString
        var folder = path.deletingLastPathComponent
        var relative = path.lastPathComponent
        while true {
            if let config = await readEditorConfig(in: folder) {
                found.append(config.properties(forPath: relative))
                if config.isRoot { break }
            }
            let parent = (folder as NSString).deletingLastPathComponent
            guard parent != folder, !parent.isEmpty else { break }
            relative = (folder as NSString).lastPathComponent + "/" + relative
            folder = parent
        }
        var properties: [String: String] = [:]
        for nearer in found.reversed() { properties.merge(nearer) { _, nearer in nearer } }
        return EditorConfigSettings(properties: properties)
    }

    private func readEditorConfig(in folder: String) async -> EditorConfigFile? {
        let url = URL(filePath: folder, directoryHint: .isDirectory).appending(path: EditorConfigFile.fileName)
        guard case .bytes(let data) = try? await snapshot(url, readingAtMost: EditorConfigFile.largestRead),
            let text = String(data: data, encoding: .utf8)
        else { return nil }
        return EditorConfigFile(parsing: text)
    }
}
