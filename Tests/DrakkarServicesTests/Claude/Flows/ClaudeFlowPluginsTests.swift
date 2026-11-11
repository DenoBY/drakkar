import CryptoKit
import DrakkarCore
import DrakkarModel
import Foundation
import Testing

@testable import DrakkarServices

/// This Mac's host names the folders of the flow plugins with the app's FlowSlug, so a project's folder keeps its path.
@Suite("Claude flow plugins on this Mac")
struct ClaudeFlowPluginsTests {
    /// The folder of a project by the app's naming: the transliterated folder name,
    /// at most 32 characters, and the first 6 bytes of the SHA-256 of the path.
    private static func appFolder(of root: URL, in support: URL) -> String {
        var path = root.standardizedFileURL.path(percentEncoded: false)
        if path.count > 1, path.hasSuffix("/") { path.removeLast() }
        let digest = SHA256.hash(data: Data(path.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        let name = FlowSlug.make(from: root.lastPathComponent, fallback: "project", reserved: ["claude", "anthropic"])
        return support.path(percentEncoded: false) + "flow-plugins/claude/projects/\(name.prefix(32))-\(digest)/"
    }

    @Test("A project's folder keeps its path, in any script")
    func samePaths() {
        let support = URL(filePath: "/Users/dev/Library/Application Support/Drakkar/", directoryHint: .isDirectory)
        let plugins = ClaudeFlowPlugins(folder: AppSupportFolder(url: support)) { _ in }
        for path in [
            "/Users/dev/Projects/My App", "/Users/dev/Projects/Проект/", "/Users/dev/Projects/Café Crème",
            "/Users/dev/Projects/claude-tools", "/Users/dev/Projects/\(String(repeating: "long-", count: 12))",
            "/Users/dev/Projects/日本",
        ] {
            let root = URL(filePath: path, directoryHint: .isDirectory)
            #expect(
                plugins.projectFolder(forProject: root).path(percentEncoded: false)
                    == Self.appFolder(of: root, in: support),
                "\(path)"
            )
        }
    }

    @Test("A server names a project's folder in ASCII as this Mac does")
    func plainNames() {
        for name in ["My App", "drakkar", "Claude-Tools_2", "a--b", "-x-", "API v2.1", "anthropic", "1234"] {
            #expect(ClaudeFlowPlugin.plainName(of: name) == ClaudeFlowPlugins.folderName(name), "\(name)")
        }
    }
}
