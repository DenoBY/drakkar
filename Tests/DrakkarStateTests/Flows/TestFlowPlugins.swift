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

    /// Where the engine builds them, the projects' folders named as the app names them.
    var setup: FlowPluginSetup {
        FlowPluginSetup(root: root, name: ClaudeFlowPlugins.folderName)
    }

    nonisolated func projectFolder(forProject root: URL) -> URL {
        ClaudeFlowPlugin.projectFolder(forProject: root, in: self.root, name: ClaudeFlowPlugins.folderName)
    }

    /// The built plugin of the flow the project at `root` follows, `nil` when it has none.
    func builtFolder(of root: URL) -> URL? {
        let link = projectFolder(forProject: URL(filePath: PathKey.normalized(root), directoryHint: .isDirectory))
            .appending(path: ClaudeFlowPlugin.pluginName).path(percentEncoded: false)
        return (try? FileManager.default.destinationOfSymbolicLink(atPath: link))
            .map { URL(filePath: $0, directoryHint: .isDirectory) }
    }

    /// Whether the plugin of the project at `root` is built from the flow named `name`.
    func isBuilt(from name: String, for root: URL) -> Bool {
        file(".claude-plugin/plugin.json", of: root)?.contains("\u{201C}\(name)\u{201D}") == true
    }

    /// The text of the file `path` of the plugin of the project at `root`, `nil` when there is none.
    func file(_ path: String, of root: URL) -> String? {
        builtFolder(of: root)
            .flatMap { FileManager.default.contents(atPath: $0.appending(path: path).path(percentEncoded: false)) }
            .flatMap { String(bytes: $0, encoding: .utf8) }
    }
}
