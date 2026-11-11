#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The id of a project on every machine: its places carry it, so a server's checkout added from this Mac's project
/// is known as the same project.
package struct ProjectID: RawRepresentable, Codable, Hashable, Sendable {
    package let rawValue: UUID

    package init(rawValue: UUID) {
        self.rawValue = rawValue
    }

    /// A new id.
    package init() {
        rawValue = UUID()
    }

    /// The id of a project first opened at `root`: the same for every reader, so a file of an older layout, read by
    /// the app and its background program at once, gives each project one id before either writes it.
    ///
    /// - Parameter root: The project's folder on this Mac.
    package init(firstOpenedAt root: URL) {
        let name = Data("drakkar-project:\(root.path(percentEncoded: false))".utf8)
        var bytes = Array(SHA256Digest.digest(of: name).prefix(16))
        // Version 8 (custom) and the RFC 4122 variant: a UUID no generator of random ones makes.
        bytes[6] = (bytes[6] & 0x0f) | 0x80
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        rawValue = UUID(
            uuid: (
                bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
            )
        )
    }

    package init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(UUID.self)
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}
