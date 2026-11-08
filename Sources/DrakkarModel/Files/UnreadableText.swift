#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Why a file's bytes are not shown as text; the editor and Review say it in the same words.
package enum UnreadableText: Error, Codable, Sendable, Hashable {
    /// A NUL byte: an image, an archive, a compiled file.
    case binary
    /// Text, but not valid UTF-8.
    case notUTF8
    /// Larger than is read, only measured.
    case tooLarge(bytes: Int)
}
