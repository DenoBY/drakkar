import DrakkarLocalFiles
import DrakkarModel
import Foundation

extension FileFlowStore {
    func flowFolder(_ flow: String) -> URL {
        root.appending(path: flow, directoryHint: .isDirectory)
    }

    func manifestFile(_ flow: String) -> URL {
        flowFolder(flow).appending(path: FlowFile.manifestName, directoryHint: .notDirectory)
    }

    func skillFile(in folder: URL) -> URL {
        folder.appending(path: FlowFile.skillFileName, directoryHint: .notDirectory)
    }

    func key(_ flow: String, _ file: String) -> String {
        "\(flow)/\(file)"
    }

    /// Writes `data` through a hidden temporary file renamed over the target, so a reader never
    /// sees half a file; a symlinked file is written at its target and keeps the target's permissions.
    ///
    /// - Parameters:
    ///   - data: The bytes.
    ///   - file: Where they go.
    ///   - key: The file's path inside `flows/`, for ``ownWrites``.
    ///   - makingFolders: `false` writes only into a folder that is there, so a skill folder removed
    ///     meanwhile is never made again.
    ///   - exclusive: `true` never replaces a file already there.
    /// - Throws: `FlowStoreError.writeFailed`.
    func write(
        _ data: Data,
        to file: URL,
        key: String,
        makingFolders: Bool = true,
        exclusive: Bool = false
    ) throws(FlowStoreError) {
        let target = file.resolvingSymlinksInPath()
        do {
            if makingFolders {
                try FileManager.default.createDirectory(
                    at: target.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
            }
            try AtomicFile.write(data, to: target, exclusive: exclusive)
        } catch {
            throw .writeFailed(path: target.path(percentEncoded: false), reason: ErrorText.of(error))
        }
        ownWrites[key] = data.sha256Hex
    }

    func remove(_ file: URL, key: String) throws(FlowStoreError) {
        do {
            try FileManager.default.removeItem(at: file)
        } catch {
            throw .writeFailed(path: file.path(percentEncoded: false), reason: error.localizedDescription)
        }
        ownWrites[key] = .some(nil)
    }

    func visibleItems(in folder: URL) -> [URL] {
        FlowLayout.visibleItems(in: folder)
    }

    func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    static func bySlug(_ flows: [Flow]) -> [String: Flow] {
        Dictionary(flows.map { ($0.slug, $0) }, uniquingKeysWith: { first, _ in first })
    }
}
