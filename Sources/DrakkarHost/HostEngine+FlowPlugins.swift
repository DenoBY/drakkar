import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The flow plugins of a machine's agents (`--plugin-dir`), which the engine builds from its copy of the Mac's flows,
/// with or without the Mac: what it keeps between its passes.
struct EngineFlowPlugins {
    /// Builds them; `nil` for an engine that builds none.
    let builder: FlowPluginBuilder?
    /// The projects the engine keeps linked, by their normalized path: those laid out on it and those clients named.
    var roots: [String: URL] = [:]
    /// The last pass, which the next waits for: passes write the same folders.
    var pass: Task<Set<String>, Never>?
}

// The engine builds every flow of its copy into a plugin and points each project it knows at its flow: on each copy a
// client sends (`flows.sync`), each change of a project's preferences, each new address of its hooks, each project
// laid out and each `flows.plugins`. Its agents load the folder whatever the Mac does; an agent's start takes it from
// `flows.plugins`.
extension HostEngine {
    /// Gives the engine the URL its agents' hooks post to, which the plugins' checks name, and rebuilds them.
    ///
    /// Returns once rebuilt: an agent started after it gets the plugins of this address.
    ///
    /// - Parameter hookURL: `http://127.0.0.1:<port>/hook` of the machine's hook server.
    package func useFlowHookURL(_ hookURL: String) async {
        guard let builder = flowPlugins.builder else { return }
        await builder.useHookURL(hookURL)
        // Re-read after await: a pass started meanwhile built with the URL before.
        _ = await linkFlowPlugins(of: nil).value
    }

    /// Links the plugin folders of the projects at `roots`, keeps them linked, and answers each one's folder.
    func flowPluginFolders(of roots: [String]) async -> [FlowPluginFolder] {
        guard let builder = flowPlugins.builder else { return roots.map { FlowPluginFolder(root: $0, folder: nil) } }
        let urls = roots.map { URL(filePath: $0, directoryHint: .isDirectory) }
        let linked = await linkFlowPlugins(of: urls).value
        return roots.map { root in
            let key = Self.pluginKey(URL(filePath: root, directoryHint: .isDirectory))
            let folder = linked.contains(key) ? builder.projectFolder(forProject: Self.pluginRoot(key)) : nil
            return FlowPluginFolder(root: root, folder: folder?.path(percentEncoded: false))
        }
    }

    /// Links the plugin folder of the project laid out at `project`, and keeps it linked.
    package func linkFlowPlugins(ofProject project: URL) {
        linkFlowPlugins(of: [project])
    }

    /// Links again the plugin folder of the project whose preferences changed, when the engine keeps it linked.
    func preferencesChanged(ofProject root: String) {
        let project = URL(filePath: root, directoryHint: .isDirectory)
        guard flowPlugins.roots[Self.pluginKey(project)] != nil else { return }
        linkFlowPlugins(of: [project])
    }

    /// Builds the flows and links the projects at `roots`, every project it keeps linked for `nil`, after the pass
    /// before; the roots named are kept linked from then on.
    ///
    /// - Returns: The pass, which gives the normalized paths of the projects whose folder points at their flow.
    @discardableResult
    func linkFlowPlugins(of roots: [URL]?) -> Task<Set<String>, Never> {
        let keys = roots.map { $0.map(Self.pluginKey) }
        for key in keys ?? [] where flowPlugins.roots[key] == nil {
            flowPlugins.roots[key] = Self.pluginRoot(key)
        }
        let previous = flowPlugins.pass
        let pass = background.run {
            _ = await previous?.value
            return await self.runFlowPluginPass(keys)
        }
        flowPlugins.pass = pass
        return pass
    }

    /// Builds the flows of the engine's copy and points the projects of `keys`, or all it keeps linked, at their flow.
    ///
    /// Without a copy it leaves the folders as they are: they were built from the last copy before the engine started.
    private func runFlowPluginPass(_ keys: [String]?) async -> Set<String> {
        guard let builder = flowPlugins.builder, flows.copy != nil else { return [] }
        let roots = (keys ?? Array(flowPlugins.roots.keys)).map { ($0, Self.pluginRoot($0)) }
        var assigned: [String: String] = [:]
        for (key, root) in roots {
            assigned[key] = await preferences.entry(for: root).flow
        }
        // Re-read after await: the copy sent meanwhile is the one built.
        guard let copy = flows.copy else { return [] }
        let projects = roots.map { key, root in
            FlowPluginProject(
                root: root,
                flow: copy.running(assigned: assigned[key])?.slug,
                plugins: copy.runningPluginLinks(assigned: assigned[key])
            )
        }
        // One plugin a flow, as its projects run it: the default flow alone, every other added to it.
        let built = copy.flows.compactMap { copy.running(assigned: $0.slug) }
        let linked = await builder.sync(flows: built, projects: projects)
        return Set(linked.map(Self.pluginKey))
    }

    /// The normalized path of a project's root, links resolved: one project, one folder.
    private static func pluginKey(_ root: URL) -> String {
        PathKey.normalized(root)
    }

    private static func pluginRoot(_ key: String) -> URL {
        URL(filePath: key, directoryHint: .isDirectory)
    }
}
