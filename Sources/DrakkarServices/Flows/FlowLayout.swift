import DrakkarCore
import DrakkarLocalFiles
import DrakkarModel
import Foundation

/// Where the lines of one flow are on disk (``FlowPlace``).
struct FlowLayout {
    /// The file or folder of one line.
    struct Item: Sendable, Hashable {
        var place: FlowPlace
        /// The line's file or folder.
        ///
        /// It never ends in `/`: with the slash a path names a symlink's target, and a move or a removal would take the
        /// user's real folder.
        var url: URL

        init(_ place: FlowPlace, in flowFolder: URL) {
            self.place = place
            url = flowFolder.appending(path: place.path, directoryHint: .notDirectory)
        }

        var id: String { place.path }
        var isFolder: Bool { place.kind.mainFile != nil }

        /// The file holding the line's text.
        var file: URL {
            place.kind.mainFile.map { url.appending(path: $0, directoryHint: .notDirectory) } ?? url
        }

        /// The file `path` of its folder.
        func file(_ path: String) -> URL {
            url.appending(path: path, directoryHint: .notDirectory)
        }

        func write(_ line: FlowLine) throws {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if let mainFile = place.kind.mainFile {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                try FlowLineFolder.write(line.files, into: url, besides: mainFile)
            }
            try AtomicFile.write(Data(line.text.utf8), to: file)
        }

        /// Whether a folder on the way to it is a symlink: what is there is the user's own, elsewhere.
        func isInsideLink(of flowFolder: URL) -> Bool {
            var folder = flowFolder
            for part in place.folder.split(separator: "/") {
                folder = folder.appending(path: String(part), directoryHint: .notDirectory)
                if FlowLayout.isSymlink(folder) { return true }
            }
            return false
        }
    }

    /// Something in the flow's folder that is not read as a line, by its path inside the folder.
    struct Problem: Sendable, Hashable {
        var path: String
        var message: String
        /// The flow is read without it, rather than keeping a last good version of it.
        var isSkipped = false
    }

    /// The lines, what every agent shares first, then each agent's; by name in each folder.
    private(set) var items: [Item] = []
    private(set) var problems: [Problem] = []

    /// Reads where the lines of the flow folder `folder` are.
    ///
    /// - Parameters:
    ///   - folder: The flow's folder.
    ///   - agents: The agents a flow may have a folder for.
    ///   - reserved: The words no line name may start with (``FlowSlug/isValid(_:reserved:)``).
    init(folder: URL, agents: [AgentKind], reserved: [String]) {
        reportUnknown(
            in: folder,
            known: FlowPlace.Kind.allCases.filter(\.isShared).map(\.folder) + agents.map(\.rawValue)
        )
        for agent in [nil] + agents.map(Optional.some) {
            if let agent {
                let own = folder.appending(path: agent.rawValue, directoryHint: .notDirectory)
                let kinds = FlowPlace.Kind.allCases.map(\.folder)
                reportUnknown(in: own, known: kinds, under: "\(agent.rawValue)/")
            }
            for kind in FlowPlace.Kind.allCases where agent != nil || kind.isShared {
                add(kind, for: agent, in: folder, reserved: reserved)
            }
        }
    }

    /// Reports the folders of `folder` that are none of `known`: they are never read and never removed.
    private mutating func reportUnknown(in folder: URL, known: [String], under prefix: String = "") {
        for entry in Self.visibleItems(in: folder) where FilePaths.isFolder(entry) {
            let name = entry.lastPathComponent
            guard !known.contains(name) else { continue }
            let message = "Drakkar does not know this folder, so nothing in it is read"
            problems.append(Problem(path: prefix + name, message: message, isSkipped: true))
        }
    }

    private mutating func add(_ kind: FlowPlace.Kind, for agent: AgentKind?, in flowFolder: URL, reserved: [String]) {
        let folder = FlowPlace.folder(of: kind, for: agent)
        for entry in Self.visibleItems(in: flowFolder.appending(path: folder, directoryHint: .notDirectory)) {
            let entryName = entry.lastPathComponent
            var name = entryName
            if let mainFile = kind.mainFile {
                guard FilePaths.isFolder(entry) else { continue }
                guard Self.exists(entry.appending(path: mainFile, directoryHint: .notDirectory)) else {
                    let message = "the folder has no \(mainFile), so nothing in it is read"
                    problems.append(Problem(path: "\(folder)/\(entryName)", message: message, isSkipped: true))
                    continue
                }
            } else {
                guard !FilePaths.isFolder(entry),
                    let place = FlowPlace.parse("\(folder)/\(entryName)", agents: agent.map { [$0] } ?? [])?.place
                else { continue }
                name = place.name
            }
            guard FlowSlug.isValid(name, reserved: reserved) else {
                let suggestion = FlowPlace(
                    agent: agent,
                    kind: kind,
                    name: FlowSlug.make(from: name, reserved: reserved)
                )
                let better = suggestion.path.dropFirst(folder.count + 1)
                problems.append(
                    Problem(
                        path: "\(folder)/\(entryName)",
                        message: "the name is not kebab-case; rename it to \(better)"
                    )
                )
                continue
            }
            items.append(Item(FlowPlace(agent: agent, kind: kind, name: name), in: flowFolder))
        }
    }

    /// The item of line `id`.
    func item(_ id: String) -> Item? {
        items.first { $0.id == id }
    }

    // MARK: - Files

    /// Whether something is at `url`, a symlink that leads nowhere too.
    static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: PathKey.plain(url)) || isSymlink(url)
    }

    /// Whether `url` itself is a symlink, not following it.
    static func isSymlink(_ url: URL) -> Bool {
        let type = (try? FileManager.default.attributesOfItem(atPath: PathKey.plain(url)))?[.type] as? FileAttributeType
        return type == .typeSymbolicLink
    }

    /// The items of `folder` but hidden ones, by name.
    ///
    /// A symlinked `folder` is listed at its target, the items named inside `folder` as it is.
    static func visibleItems(in folder: URL) -> [URL] {
        let target = folder.resolvingSymlinksInPath().path(percentEncoded: false)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: target)) ?? []
        return names.filter { !$0.hasPrefix(".") }.sorted().map {
            folder.appending(path: $0, directoryHint: .notDirectory)
        }
    }
}
