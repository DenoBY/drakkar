import DrakkarLocalFiles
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

/// A project for ``FlowPluginBuilder/sync(flows:projects:)``: its folder should point at `flow`.
package struct FlowPluginProject: Sendable, Hashable {
    /// The project's root folder.
    package var root: URL
    /// Slug of the flow the agent follows there; `nil` when there is none, which empties its folder.
    package var flow: String?
    /// Imported plugins the flow loads besides its own, allowed and without a clash of names.
    package var plugins: [FlowPluginLink]

    package init(root: URL, flow: String?, plugins: [FlowPluginLink] = []) {
        self.root = root
        self.flow = flow
        self.plugins = plugins
    }
}

/// Where a machine's host builds its Claude Code agents' flow plugins.
package struct FlowPluginSetup: Sendable {
    /// The plugins' root, `<data folder>/flow-plugins/claude/` (``ClaudeFlowPlugin/root(in:)``).
    package var root: URL
    /// Makes the readable part of a project's folder name (``ClaudeFlowPlugin/projectKey(for:name:)``): the app's
    /// own on a Mac, so its folders keep their names, ``ClaudeFlowPlugin/plainName(of:)`` on a server.
    package var name: @Sendable (String) -> String

    package init(root: URL, name: @escaping @Sendable (String) -> String = ClaudeFlowPlugin.plainName(of:)) {
        self.root = root
        self.name = name
    }
}

/// Builds each flow into a Claude Code plugin and gives each project a folder with links to its plugins, in the layout
/// ``ClaudeFlowPlugin`` describes.
///
/// A built folder is named by its contents and never changes, so a `claude` that got its real path keeps the scripts its
/// hooks call for its whole life: with a path that moves, a rebuild under an open session would leave its hooks a file
/// that is not there, which denies every edit. A change of the flow builds another folder and swaps the project's symlink
/// in one `rename`; the shim follows it as `claude` starts.
///
/// A folder goes ``keptFor`` after it was last a project's, unless a running program still names it.
package actor FlowPluginBuilder {
    /// How long a folder no project links stays: a session may lie open for days, and the machine may not tell which
    /// programs run.
    static let keptFor: TimeInterval = 30 * 24 * 60 * 60

    private let builtRoot: URL
    private let projectsRoot: URL
    /// The folder of the plugins imported on this machine: only those are linked.
    private let importedRoot: String
    private let root: URL
    private let name: @Sendable (String) -> String
    private let platform: any HostPlatform

    /// Creates a builder; nothing is written until a build, a link or a sync.
    package init(setup: FlowPluginSetup, platform: any HostPlatform) {
        root = setup.root
        builtRoot = setup.root.appending(path: "built", directoryHint: .isDirectory)
        projectsRoot = setup.root.appending(path: "projects", directoryHint: .isDirectory)
        importedRoot = setup.root.appending(path: "imported", directoryHint: .isDirectory).path(percentEncoded: false)
        name = setup.name
        self.platform = platform
    }

    // MARK: - Paths

    /// The folder the agent loads the plugins from in the project at `root`.
    nonisolated package func projectFolder(forProject root: URL) -> URL {
        ClaudeFlowPlugin.projectFolder(forProject: root, in: self.root, name: name)
    }

    // MARK: - Writing

    /// Builds every flow, points each project at its flow and drops the folders nothing uses any more.
    ///
    /// A project whose flow is `nil`, missing or could not be built loses its folder, so nothing passes a folder with
    /// no plugin in it.
    ///
    /// - Parameters:
    ///   - flows: Every flow, the lines that may not run already off.
    ///   - projects: The projects to link.
    /// - Returns: The folders of the plugins of each project linked, by its root: the flow's, then the imported ones.
    @discardableResult
    package func sync(flows: [Flow], projects: [FlowPluginProject]) -> [URL: [URL]] {
        markLinked()
        var built: [String: URL] = [:]
        for flow in flows {
            do {
                built[flow.slug] = try build(flow)
            } catch {
                platform.log.error("Building the plugin of a flow failed", error: error)
            }
        }
        let current = Set(built.values.map(\.lastPathComponent))
        unlinkGone(current: current, except: Set(projects.map { projectFolder(forProject: $0.root).lastPathComponent }))
        var linked: [URL: [URL]] = [:]
        for project in projects {
            guard let folder = project.flow.flatMap({ built[$0] }) else {
                unlink(project.root)
                continue
            }
            do {
                try link(project.root, to: folder)
                linked[project.root] = [folder] + linkPlugins(project.plugins, into: project.root)
            } catch {
                platform.log.error("Linking a project's flow failed", error: error)
                // A link left behind would point at a flow the project no longer follows.
                unlink(project.root)
            }
        }
        removeOld(except: current)
        return linked
    }

    /// Removes the folder of the project at `root`, so its agents get no `--plugin-dir` for it.
    ///
    /// The folder holds only symlinks: `drakkar` and the imported plugins. Anything else in it stays, and so does
    /// the folder.
    package func unlink(_ root: URL) {
        unlink(folder: projectFolder(forProject: root))
    }

    /// Removes the folders of projects the engine was not told of, such as those linked before the host started again,
    /// whose link leads to no plugin as the flows are now: the shim would hand claude lines the user took back since.
    private func unlinkGone(current: Set<String>, except told: Set<String>) {
        for (key, folder) in linkedFolders() where !told.contains(key) && !current.contains(folder.lastPathComponent) {
            unlink(folder: projectsRoot.appending(path: key, directoryHint: .isDirectory))
        }
    }

    /// Where the `drakkar` link of each project's folder leads, by the folder's name.
    private func linkedFolders() -> [String: URL] {
        let projects = projectsRoot.path(percentEncoded: false)
        var folders: [String: URL] = [:]
        for key in (try? FileManager.default.contentsOfDirectory(atPath: projects)) ?? [] {
            let link = projectsRoot.appending(path: key).appending(path: ClaudeFlowPlugin.pluginName)
            folders[key] =
                (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path(percentEncoded: false)))
                .map { URL(filePath: $0) }
        }
        return folders
    }

    /// Dates the built folders the projects link now, before this pass links others: their time counts from here.
    private func markLinked() {
        for folder in Set(linkedFolders().values) {
            utimes(folder.path(percentEncoded: false), nil)
        }
    }

    /// Removes the links in a project's folder, then the folder when nothing else is left in it.
    private func unlink(folder: URL) {
        removeLinks(in: folder, except: [])
        // rmdir(2) removes only an empty folder.
        rmdir(folder.path(percentEncoded: false))
    }

    /// Links each of `plugins` into the folder of the project at `root` next to `drakkar` and removes links to plugins
    /// the flow no longer loads.
    ///
    /// A plugin outside this machine's `imported/` is not linked: its folder is another machine's. A plugin named
    /// `drakkar`, or like one before it, is refused: claude would load only one of them.
    ///
    /// - Returns: The folders linked, in the order of `plugins`.
    private func linkPlugins(_ plugins: [FlowPluginLink], into root: URL) -> [URL] {
        let folder = projectFolder(forProject: root)
        var kept: Set<String> = [ClaudeFlowPlugin.pluginName]
        var linked: [URL] = []
        for plugin in plugins {
            let path = PathKey.standard(plugin.folder)
            guard PathKey.isStrictlyInside(path, importedRoot) else { continue }
            guard FlowSlug.isValid(plugin.name, reserved: ClaudeFlowPlugin.reservedNames),
                kept.insert(plugin.name).inserted
            else {
                platform.log.error("An imported plugin's name clashes; it is not linked")
                continue
            }
            do {
                try replaceLink(folder.appending(path: plugin.name), with: plugin.folder.path(percentEncoded: false))
                linked.append(plugin.folder)
            } catch {
                kept.remove(plugin.name)
                platform.log.error("Linking an imported plugin failed", error: error)
            }
        }
        removeLinks(in: folder, except: kept)
        return linked
    }

    /// Removes the symlinks in `folder` but those named in `kept`; other files stay.
    private func removeLinks(in folder: URL, except kept: Set<String>) {
        let items = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        for item in items where !kept.contains(item) {
            let path = folder.appending(path: item).path(percentEncoded: false)
            if Self.kind(of: path) == S_IFLNK {
                // Removes the link itself, never what it points at.
                try? FileManager.default.removeItem(atPath: path)
            }
        }
    }

    /// Builds the plugin of `flow`, unless its folder is there already with the files it should have.
    ///
    /// - Returns: The plugin's folder, named by its contents.
    /// - Throws: ``FlowPluginFailure``.
    @discardableResult
    package func build(_ flow: Flow) throws(FlowPluginFailure) -> URL {
        let files = ClaudeFlowPlugin.allFiles(of: flow, log: platform.log)
        let name = ClaudeFlowPlugin.buildName(of: files)
        let target = builtRoot.appending(path: name, directoryHint: .isDirectory)
        if Self.read(target) == files {
            return target
        }
        let staging = builtRoot.appending(path: ".\(name).\(UUID().uuidString).tmp", directoryHint: .isDirectory)
        do {
            try Self.write(files, into: staging)
            try replace(target, with: staging)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw FlowPluginFailure(error)
        }
        return target
    }

    /// Points the folder of the project at `root` at the built plugin in `folder`.
    ///
    /// - Returns: The project's folder.
    /// - Throws: ``FlowPluginFailure``.
    @discardableResult
    package func link(_ root: URL, to folder: URL) throws(FlowPluginFailure) -> URL {
        let project = projectFolder(forProject: root)
        try replaceLink(
            project.appending(path: ClaudeFlowPlugin.pluginName, directoryHint: .notDirectory),
            with: folder.path(percentEncoded: false)
        )
        return project
    }

    /// Points the symlink `link` at `destination` in one `rename`, creating its folder when needed.
    private func replaceLink(_ link: URL, with destination: String) throws(FlowPluginFailure) {
        let path = link.path(percentEncoded: false)
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) == destination {
            return
        }
        let folder = link.deletingLastPathComponent()
        let temporary = folder.appending(path: ".\(link.lastPathComponent).\(UUID().uuidString).tmp")
        let made = temporary.path(percentEncoded: false)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw FlowPluginFailure(error)
        }
        guard symlink(destination, made) == 0 else { throw FlowPluginFailure(errno: errno) }
        // rename(2) replaces the old symlink itself, never what it points at.
        guard rename(made, path) == 0 else {
            let failure = FlowPluginFailure(errno: errno)
            try? FileManager.default.removeItem(atPath: made)
            throw failure
        }
    }

    /// Removes the built folders no project linked for ``keptFor``, but those of `current` and those a running program
    /// names, and folders a crash left half written.
    private func removeOld(except current: Set<String>) {
        let items = (try? FileManager.default.contentsOfDirectory(atPath: builtRoot.path(percentEncoded: false))) ?? []
        for item in items where item.hasPrefix(".") {
            try? FileManager.default.removeItem(at: builtRoot.appending(path: item))
        }
        let limit = Date().addingTimeInterval(-Self.keptFor)
        let old = items.filter { item in
            guard !item.hasPrefix("."), !current.contains(item) else { return false }
            let path = builtRoot.appending(path: item).path(percentEncoded: false)
            let lastLinked = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
            return lastLinked.map { $0 < limit } ?? false
        }
        guard !old.isEmpty else { return }
        let table = platform.processTable
        let arguments = table.allPIDs().flatMap { table.arguments(of: $0) ?? [] }
        let folders = Set([builtRoot.path(percentEncoded: false), PathKey.real(builtRoot) + "/"])
        for item in old
        where !arguments.contains(where: { argument in folders.contains { argument.contains($0 + item) } }) {
            try? FileManager.default.removeItem(at: builtRoot.appending(path: item))
        }
    }

    /// Puts `staging` in place of `target` in one step; the old folder goes with `staging`.
    ///
    /// Where the machine cannot swap the two, the old folder steps aside first: a `claude` starting just then finds no
    /// plugin, never half of one.
    private func replace(_ target: URL, with staging: URL) throws {
        let from = staging.path(percentEncoded: false)
        let to = target.path(percentEncoded: false)
        guard Self.kind(of: to) != nil else {
            guard rename(from, to) == 0 else { throw FlowPluginFailure(errno: errno) }
            return
        }
        switch platform.exchange(from, to) {
        case nil:
            break
        case ENOSYS, EINVAL, ENOTSUP, EOPNOTSUPP:
            let aside = builtRoot.appending(path: ".\(target.lastPathComponent).\(UUID().uuidString).old")
            guard rename(to, aside.path(percentEncoded: false)) == 0 else { throw FlowPluginFailure(errno: errno) }
            guard rename(from, to) == 0 else {
                let failure = FlowPluginFailure(errno: errno)
                rename(aside.path(percentEncoded: false), to)
                throw failure
            }
            try? FileManager.default.removeItem(at: aside)
            return
        case let error?:
            throw FlowPluginFailure(errno: error)
        }
        try? FileManager.default.removeItem(at: staging)
    }

    /// Writes `files` under `folder`, read-only, executable ones with `r-xr-xr-x`.
    ///
    /// - Throws: The file system's error.
    static func write(_ files: [String: ClaudeFlowPlugin.PluginFile], into folder: URL) throws {
        let manager = FileManager.default
        for (path, file) in files {
            let url = folder.appending(path: path, directoryHint: .notDirectory)
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try AtomicFile.write(file.data, to: url, mode: file.executable ? 0o555 : 0o444)
        }
    }

    /// Every file under `folder` by its relative path, `nil` when the folder cannot be read or holds a link.
    private static func read(_ folder: URL) -> [String: ClaudeFlowPlugin.PluginFile]? {
        guard kind(of: folder.path(percentEncoded: false)) == S_IFDIR else { return nil }
        var files: [String: ClaudeFlowPlugin.PluginFile] = [:]
        var folders = [""]
        while let relative = folders.popLast() {
            let path =
                relative.isEmpty
                ? folder.path(percentEncoded: false)
                : folder.appending(path: relative)
                    .path(percentEncoded: false)
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return nil }
            for name in names {
                let inner = relative.isEmpty ? name : relative + "/" + name
                let full = folder.appending(path: inner).path(percentEncoded: false)
                var info = stat()
                guard lstat(full, &info) == 0 else { return nil }
                switch info.st_mode & S_IFMT {
                case S_IFDIR:
                    folders.append(inner)
                case S_IFREG:
                    guard let data = FileManager.default.contents(atPath: full) else { return nil }
                    files[inner] = ClaudeFlowPlugin.PluginFile(data: data, executable: info.st_mode & 0o111 != 0)
                default:
                    return nil
                }
            }
        }
        return files
    }

    /// The kind of the item at `path` (`S_IFDIR`, `S_IFLNK`…), its links not followed; `nil` when there is none.
    private static func kind(of path: String) -> mode_t? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return info.st_mode & S_IFMT
    }
}

/// Why a flow's plugin was not built or linked.
package struct FlowPluginFailure: Error, Sendable, Hashable {
    /// What the file system said.
    package var reason: String

    package init(reason: String) {
        self.reason = reason
    }

    init(errno code: Int32) {
        reason = String(cString: strerror(code))
    }

    /// The failure `error` tells.
    init(_ error: any Error) {
        reason = (error as? FlowPluginFailure)?.reason ?? ErrorText.of(error)
    }
}

extension FlowPluginFailure: UserFacingError {
    package var sentence: String { reason }
}
