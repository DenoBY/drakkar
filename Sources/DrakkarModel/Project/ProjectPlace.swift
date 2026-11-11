#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The main checkout of a project on one machine; a project has at most one place per machine.
package struct ProjectPlace: Sendable, Hashable, Codable {
    /// The machine the checkout is on.
    package var hostId: HostID
    /// The checkout's folder on that machine.
    package var path: URL

    package init(hostId: HostID, path: URL) {
        self.hostId = hostId
        self.path = path
    }

    private enum CodingKeys: String, CodingKey {
        case hostId = "host"
        case path
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hostId = try container.decode(HostID.self, forKey: .hostId)
        // The machine's own path, which may name no folder of this Mac: a path, not a file URL.
        let path = try container.decode(String.self, forKey: .path)
        guard path.hasPrefix("/") else {
            throw DecodingError.dataCorruptedError(
                forKey: .path,
                in: container,
                debugDescription: "Not an absolute path"
            )
        }
        self.path = URL(filePath: path, directoryHint: .isDirectory)
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(hostId, forKey: .hostId)
        try container.encode(path.path(percentEncoded: false), forKey: .path)
    }
}
