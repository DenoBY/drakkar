import DrakkarCore
import DrakkarModel
import Foundation

/// A flow's folder in the format before flows were folders of the agents' own files, as it is on disk; nothing in it is
/// written.
///
/// Lines were `<id>.md` files and skill folders `<id>/SKILL.md`, at the root or in a folder named by their set.
struct OldFlowFolder {
    /// A line's file or skill folder.
    struct Item {
        var id: String
        /// The file, or the skill folder.
        var url: URL
        var isSkillFolder: Bool
        var set: String?

        var file: URL {
            isSkillFolder ? url.appending(path: OldFlowFile.skillFileName, directoryHint: .notDirectory) : url
        }
    }

    var manifest: OldFlowManifest
    /// The files and folders of lines, the root first, in the order of `flow.json`.
    var items: [Item] = []
    /// What else is at the root: files and folders of the user's own.
    var others: [URL] = []

    /// Why a folder stays as it is.
    struct Failure: Error {
        var reason: String
    }

    /// Whether `folder` holds a flow of the old format.
    static func isOld(_ folder: URL) -> Bool {
        let fields = (try? Data(contentsOf: manifestFile(folder)))
            .flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }?.objectValue
        if let fields {
            guard fields["version"]?.intValue ?? 1 < FlowFile.version else { return false }
            if fields["lines"] != nil || fields["sets"] != nil { return true }
            if fields["items"] != nil || fields["groups"] != nil { return false }
        }
        let writtenByHandAsTodays = !FlowLayout(folder: folder, agents: [.claude], reserved: []).items.isEmpty
        guard !writtenByHandAsTodays else { return false }
        return FlowLayout.visibleItems(in: folder).contains { item in
            FilePaths.isFolder(item)
                ? isSkillFolder(item)
                : item.pathExtension == OldFlowFile.lineExtension && startsWithHeader(item)
        }
    }

    /// Reads the folder.
    ///
    /// - Throws: ``Failure`` when `flow.json` or a set in it does not read: without it the lines would lose their names'
    ///   order and their sets.
    init(_ folder: URL, reserved: [String]) throws(Failure) {
        manifest = try Self.readManifest(folder, reserved: reserved)
        let sets = Set(manifest.sets.map(\.id))
        var setFolders: [String: URL] = [:]
        for name in Self.names(in: folder) where name != OldFlowFile.manifestName && !name.hasSuffix(".tmp") {
            let url = folder.appending(path: name, directoryHint: .notDirectory)
            let isFolder = FilePaths.isFolder(url)
            if name.hasPrefix(".") {
                if name != ".DS_Store" { others.append(url) }
            } else if isFolder, Self.isSkillFolder(url) {
                items.append(Item(id: name, url: url, isSkillFolder: true))
            } else if isFolder, sets.contains(name) {
                setFolders[name] = url
            } else if !isFolder, url.pathExtension == OldFlowFile.lineExtension {
                items.append(Item(id: url.deletingPathExtension().lastPathComponent, url: url, isSkillFolder: false))
            } else {
                others.append(url)
            }
        }
        for set in manifest.sets {
            for url in setFolders[set.id].map(FlowLayout.visibleItems) ?? [] {
                if Self.isSkillFolder(url) {
                    items.append(Item(id: url.lastPathComponent, url: url, isSkillFolder: true, set: set.id))
                } else if !FilePaths.isFolder(url), url.pathExtension == OldFlowFile.lineExtension {
                    let id = url.deletingPathExtension().lastPathComponent
                    items.append(Item(id: id, url: url, isSkillFolder: false, set: set.id))
                }
            }
        }
        let order = Dictionary(manifest.lines.enumerated().map { ($1, $0) }) { first, _ in first }
        items = items.enumerated().sorted {
            (order[$0.element.id] ?? .max, $0.offset) < (order[$1.element.id] ?? .max, $1.offset)
        }.map(\.element)
    }

    private static func readManifest(_ folder: URL, reserved: [String]) throws(Failure) -> OldFlowManifest {
        let file = manifestFile(folder)
        guard FileManager.default.fileExists(atPath: PathKey.plain(file)) else {
            return OldFlowManifest(name: folder.lastPathComponent)
        }
        do {
            var skipped: [OldFlowFileError] = []
            let manifest = try OldFlowFile.parseManifest(Data(contentsOf: file), skipped: &skipped, reserved: reserved)
            if let first = skipped.first { throw first }
            return manifest
        } catch {
            throw Failure(reason: (error as? OldFlowFileError)?.description ?? ErrorText.of(error))
        }
    }

    private static func manifestFile(_ folder: URL) -> URL {
        folder.appending(path: OldFlowFile.manifestName, directoryHint: .notDirectory)
    }

    private static func names(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: PathKey.plain(folder))) ?? []).sorted()
    }

    private static func isSkillFolder(_ url: URL) -> Bool {
        FilePaths.isFolder(url)
            && FileManager.default.fileExists(
                atPath: PathKey.plain(url.appending(path: OldFlowFile.skillFileName, directoryHint: .notDirectory))
            )
    }

    private static func startsWithHeader(_ file: URL) -> Bool {
        (try? Data(contentsOf: file))?.starts(with: Data("---".utf8)) == true
    }
}
