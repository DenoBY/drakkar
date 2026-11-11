import DrakkarHost
import DrakkarModel
import DrakkarServices
import Foundation
import Synchronization

/// The flow plugins this Mac's in-process host builds, as the app's, in a folder of the test's own that goes with the
/// object: the engine is the one `LocalHost.inProcess` made with them.
final class TestFlowPlugins: FlowPlugins, Sendable {
    /// The folder they are in, `nil` for one the caller keeps.
    private let own: URL?
    /// The plugins' root.
    let root: URL
    /// The engine that builds them.
    let engine = Mutex<HostEngine?>(nil)

    /// - Parameter folder: The data folder they go in, which the caller removes; `nil` for one of their own.
    init(in folder: URL? = nil) {
        own =
            folder == nil
            ? FileManager.default.temporaryDirectory
                .appending(path: "drakkar-plugins-\(UUID().uuidString)", directoryHint: .isDirectory) : nil
        root = ClaudeFlowPlugin.root(in: folder ?? own ?? FileManager.default.temporaryDirectory)
    }

    deinit {
        if let own { try? FileManager.default.removeItem(at: own) }
    }

    /// The folder the plugin of `flow` is built into.
    func builtFolder(of flow: String) -> URL {
        root.appending(path: "built/\(flow)", directoryHint: .isDirectory)
    }

    /// Where the engine builds them, the projects' folders named as the app names them.
    var setup: FlowPluginSetup {
        FlowPluginSetup(root: root, name: ClaudeFlowPlugins.folderName)
    }

    nonisolated func projectFolder(forProject root: URL) -> URL {
        ClaudeFlowPlugin.projectFolder(forProject: root, in: self.root, name: ClaudeFlowPlugins.folderName)
    }

    func useHookEndpoint(_ endpoint: HookEndpoint) async {
        await engine.withLock { $0 }?.useFlowHookURL(endpoint.address.hookURL)
    }

    /// The flow the folder of the project at `root` points at, `nil` when it has none.
    func flow(of root: URL) -> String? {
        let link = projectFolder(forProject: URL(filePath: PathKey.normalized(root), directoryHint: .isDirectory))
            .appending(path: ClaudeFlowPlugin.pluginName).path(percentEncoded: false)
        return (try? FileManager.default.destinationOfSymbolicLink(atPath: link))
            .map { URL(filePath: $0).lastPathComponent }
    }

    /// The text of the file `path` of the plugin built of `flow`, `nil` when there is none.
    func file(_ path: String, of flow: String) -> String? {
        let file = builtFolder(of: flow).appending(path: path).path(percentEncoded: false)
        return FileManager.default.contents(atPath: file).flatMap { String(bytes: $0, encoding: .utf8) }
    }
}
