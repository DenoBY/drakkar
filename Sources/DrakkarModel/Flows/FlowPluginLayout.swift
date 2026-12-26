#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package struct FlowPluginFile: Sendable, Hashable {
    package var data: Data
    package var executable: Bool

    package init(data: Data, executable: Bool = false) {
        self.data = data
        self.executable = executable
    }
}

/// Where a machine keeps the plugins it builds of the flows for its agents: what the host that builds them
/// (`FlowPluginBuilder`) and the window that names a project's folder before it is linked share.
///
/// Under an agent's root, `<data folder>/flow-plugins/<agent>/`:
///
///     built/<hash>/                      what the agent's ``FlowDialect`` made of a flow
///     projects/<key>/drakkar → built/<hash>        one symlink per project
///
/// A built folder is named by the hash of its files, which are read-only, and never changes: a session gets its real path,
/// not the project's symlink, and keeps the scripts its hooks call while the flow is changed and built again.
package enum FlowPluginLayout {
    package static let folderName = "flow-plugins"
    package static let pluginName = "drakkar"
    static let keyNameLength = 32

    package static func root(of agent: AgentKind, in dataFolder: URL) -> URL {
        dataFolder.appending(path: folderName, directoryHint: .isDirectory)
            .appending(path: agent.rawValue, directoryHint: .isDirectory)
    }

    /// The folder the agent loads the plugins from in the project at `project`, under the plugins' root `root`.
    ///
    /// - Parameters:
    ///   - project: The project's root.
    ///   - root: The plugins' root (``root(of:in:)``).
    ///   - name: Makes the readable part of the folder's name from the project's folder name (``projectKey(for:name:)``).
    /// - Returns: `<root>/projects/<key>/`, which may not exist yet.
    package static func projectFolder(
        forProject project: URL,
        in root: URL,
        name: (String) -> String = Self.plainName(of:)
    ) -> URL {
        root.appending(path: "projects", directoryHint: .isDirectory)
            .appending(path: projectKey(for: project, name: name), directoryHint: .isDirectory)
    }

    /// A stable folder name for the project at `root`: its folder name, readable, and a hash of the whole path, so
    /// two projects named alike never share one.
    ///
    /// - Parameters:
    ///   - root: The project's root.
    ///   - name: Makes the readable part from the project's folder name: a slug, at most 32 characters of it kept. The
    ///     app's transliterates any script (`FlowSlug.make`, which needs ICU); ``plainName(of:)`` keeps ASCII only.
    /// - Returns: `<name>-<12 hex of the SHA-256 of the path>`.
    package static func projectKey(for root: URL, name: (String) -> String = Self.plainName(of:)) -> String {
        let path = PathKey.standard(root)
        let digest = SHA256Digest.hex(of: Data(path.utf8)).prefix(12)
        return "\(name(root.lastPathComponent).prefix(keyNameLength))-\(digest)"
    }

    /// The readable part of a project's folder name without ICU: its ASCII letters and digits lowercased, every run of
    /// anything else one `-`, the words agents reserve dropped from its start, `project` when nothing is left.
    ///
    /// The same as the app's for a name in ASCII; a name in another script reads `project`, its folder still told
    /// apart by the hash.
    package static func plainName(of folder: String) -> String {
        var slug = ""
        for scalar in folder.unicodeScalars {
            if ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) {
                slug.unicodeScalars.append(scalar)
            } else if ("A"..."Z").contains(scalar), let lower = Unicode.Scalar(scalar.value + 32) {
                slug.unicodeScalars.append(lower)
            } else if !slug.isEmpty, !slug.hasSuffix("-") {
                slug += "-"
            }
        }
        slug = trimmed(slug)
        while let word = AgentDefinitions.known.reservedFlowNames.first(where: {
            slug == $0 || slug.hasPrefix("\($0)-")
        }) {
            slug = trimmed(String(slug.dropFirst(word.count)))
        }
        slug = trimmed(String(slug.prefix(48)))
        return slug.isEmpty ? "project" : slug
    }

    private static func trimmed(_ slug: String) -> String {
        slug.trimming(ScalarSet(charactersIn: "-"))
    }

    /// The name of the folder `files` are built into: the start of the SHA-256 of their paths, execute bits and bytes.
    package static func buildName(of files: [String: FlowPluginFile]) -> String {
        var bytes = Data()
        for (path, file) in files.sorted(by: { $0.key < $1.key }) {
            bytes +=
                Data("\(path.utf8.count):\(path):\(file.executable ? "x" : "-"):\(file.data.count):".utf8) + file.data
        }
        return String(SHA256Digest.hex(of: bytes).prefix(32))
    }
}
