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

/// Builds each flow into a Claude Code plugin and gives each project a folder that `--plugin-dir` loads, in the layout
/// ``ClaudeFlowPlugin`` describes.
///
/// A project's folder never moves: `claude` gets the same `--plugin-dir` for its whole life, a change of flow swaps the
/// symlink, a change in the flow rebuilds the folder it points at. Both are replaced in one step
/// (``HostPlatform/exchange(_:_:)``, `rename`), so a starting `claude` never reads half a plugin.
package actor FlowPluginBuilder {
    private let root: URL
    private let builtRoot: URL
    private let projectsRoot: URL
    /// The folder of the plugins imported on this machine: only those are linked.
    private let importedRoot: String
    private let name: @Sendable (String) -> String
    private let platform: any HostPlatform
    /// Where the agents' hooks post; until it is known plugins get no hooks.
    private var hookURL: String?

    /// Creates a builder; nothing is written until a build, a link or a sync.
    package init(setup: FlowPluginSetup, platform: any HostPlatform) {
        root = setup.root
        builtRoot = setup.root.appending(path: "built", directoryHint: .isDirectory)
        projectsRoot = setup.root.appending(path: "projects", directoryHint: .isDirectory)
        importedRoot = setup.root.appending(path: "imported", directoryHint: .isDirectory).path(percentEncoded: false)
        name = setup.name
        self.platform = platform
    }

    /// Sets where the agents' hooks post, for the builds that follow.
    package func useHookURL(_ hookURL: String) {
        self.hookURL = hookURL
    }

    // MARK: - Paths

    /// The folder the agent loads the plugins from in the project at `root`.
    nonisolated package func projectFolder(forProject root: URL) -> URL {
        ClaudeFlowPlugin.projectFolder(forProject: root, in: self.root, name: name)
    }

    /// The folder `flow` is built into.
    nonisolated package func builtFolder(of flow: String) -> URL {
        builtRoot.appending(path: flow, directoryHint: .isDirectory)
    }

    // MARK: - Writing

    /// Builds every flow, drops the plugins of flows that are gone and points each project at its flow.
    ///
    /// A project whose flow is `nil`, missing or could not be built loses its folder, so nothing passes a folder with
    /// no plugin in it.
    ///
    /// - Parameters:
    ///   - flows: Every flow, the lines that may not run already off.
    ///   - projects: The projects to link.
    /// - Returns: The roots of the projects whose folder now points at their flow.
    @discardableResult
    package func sync(flows: [Flow], projects: [FlowPluginProject]) -> Set<URL> {
        var built: Set<String> = []
        for flow in flows {
            do {
                try build(flow)
                built.insert(flow.slug)
            } catch {
                platform.log.error("Building the plugin of a flow failed", detail: error.reason)
            }
        }
        removeBuilt(except: Set(flows.map(\.slug)))
        unlinkGone()
        var linked: Set<URL> = []
        for project in projects {
            guard let flow = project.flow, built.contains(flow) else {
                unlink(project.root)
                continue
            }
            do {
                try link(project.root, to: flow)
                linkPlugins(project.plugins, into: project.root)
                linked.insert(project.root)
            } catch {
                platform.log.error("Linking a project's flow failed", detail: error.reason)
                // A link left behind would point at a flow the project no longer follows.
                unlink(project.root)
            }
        }
        return linked
    }

    /// Removes the folder of the project at `root`, so its agents get no `--plugin-dir` for it.
    ///
    /// The folder holds only symlinks: `drakkar` and the imported plugins. Anything else in it stays, and so does
    /// the folder.
    package func unlink(_ root: URL) {
        unlink(folder: projectFolder(forProject: root))
    }

    /// Removes the folders of projects whose flow's plugin is gone, the engine knowing them or not, such as those
    /// linked before the host started again: a folder left behind would hand claude a `drakkar` that leads nowhere.
    private func unlinkGone() {
        let root = projectsRoot.path(percentEncoded: false)
        for key in (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? [] {
            let folder = projectsRoot.appending(path: key, directoryHint: .isDirectory)
            let link = folder.appending(path: ClaudeFlowPlugin.pluginName).path(percentEncoded: false)
            guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: link),
                Self.kind(of: destination) != S_IFDIR
            else { continue }
            unlink(folder: folder)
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
    private func linkPlugins(_ plugins: [FlowPluginLink], into root: URL) {
        let folder = projectFolder(forProject: root)
        var kept: Set<String> = [ClaudeFlowPlugin.pluginName]
        for plugin in plugins {
            let path = plugin.folder.standardizedFileURL.path(percentEncoded: false)
            guard path.hasPrefix(importedRoot), !path.contains("/../") else { continue }
            guard FlowSlug.isValid(plugin.name, reserved: ClaudeFlowPlugin.reservedNames),
                kept.insert(plugin.name).inserted
            else {
                platform.log.error("An imported plugin's name clashes; it is not linked")
                continue
            }
            do {
                try replaceLink(folder.appending(path: plugin.name), with: plugin.folder.path(percentEncoded: false))
            } catch {
                kept.remove(plugin.name)
                platform.log.error("Linking an imported plugin failed", detail: error.reason)
            }
        }
        removeLinks(in: folder, except: kept)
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

    /// Writes the plugin of `flow` into ``builtFolder(of:)``, unless it is there already as it would be.
    ///
    /// - Returns: The plugin's folder.
    /// - Throws: ``FlowPluginFailure``.
    @discardableResult
    package func build(_ flow: Flow) throws(FlowPluginFailure) -> URL {
        try Self.checkName(flow.slug)
        let target = builtFolder(of: flow.slug)
        let hooks = hookURL.flatMap { FlowHooks.json(for: flow, hookURL: $0, log: platform.log) }
        let files = ClaudeFlowPlugin.allFiles(of: flow, hooks: hooks)
        if Self.read(target) == files {
            return target
        }
        let staging = builtRoot.appending(path: ".\(flow.slug).\(UUID().uuidString).tmp", directoryHint: .isDirectory)
        do {
            try Self.write(files, into: staging)
            try replace(target, with: staging)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw FlowPluginFailure(error)
        }
        return target
    }

    /// Points the folder of the project at `root` at the built plugin of `flow`.
    ///
    /// - Returns: The project's folder.
    /// - Throws: ``FlowPluginFailure``.
    @discardableResult
    package func link(_ root: URL, to flow: String) throws(FlowPluginFailure) -> URL {
        try Self.checkName(flow)
        let folder = projectFolder(forProject: root)
        try replaceLink(
            folder.appending(path: ClaudeFlowPlugin.pluginName, directoryHint: .notDirectory),
            with: builtFolder(of: flow).path(percentEncoded: false)
        )
        return folder
    }

    /// Refuses a flow whose name is no kebab-case slug: it names a folder of ``builtRoot``, and `..` or a `/` would
    /// lead out of it.
    private static func checkName(_ flow: String) throws(FlowPluginFailure) {
        guard FlowSlug.isValid(flow, reserved: []) else {
            throw FlowPluginFailure(reason: "\(flow) is no name of a flow")
        }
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

    /// Removes built plugins whose flow is gone, and folders a crash left half written.
    private func removeBuilt(except flows: Set<String>) {
        let items = (try? FileManager.default.contentsOfDirectory(atPath: builtRoot.path(percentEncoded: false))) ?? []
        for item in items where !flows.contains(item) {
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

    /// Writes `files` under `folder`, executable ones with `rwxr-xr-x`.
    ///
    /// - Throws: The file system's error.
    static func write(_ files: [String: ClaudeFlowPlugin.PluginFile], into folder: URL) throws {
        let manager = FileManager.default
        for (path, file) in files {
            let url = folder.appending(path: path, directoryHint: .notDirectory)
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try file.data.write(to: url)
            if file.executable {
                try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path(percentEncoded: false))
            }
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
        reason = (error as? FlowPluginFailure)?.reason ?? String(describing: error)
    }
}
