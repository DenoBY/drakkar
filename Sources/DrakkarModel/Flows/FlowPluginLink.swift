#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// An imported plugin linked into a project's plugin folder next to the flow's own.
///
/// It goes to the hosts with the copy of the flows (``FlowsCopy/plugins``), its folder as a path.
package struct FlowPluginLink: Sendable, Hashable, Codable {
    /// The link's name in the project's folder.
    package var name: String
    /// The plugin's folder.
    package var folder: URL

    package init(name: String, folder: URL) {
        self.name = name
        self.folder = folder
    }

    private enum CodingKeys: String, CodingKey {
        case name, folder
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        folder = URL(filePath: try container.decode(String.self, forKey: .folder), directoryHint: .isDirectory)
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(folder.path(percentEncoded: false), forKey: .folder)
    }
}
