import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

struct ScratchFolder: Sendable {
    let url: URL

    var path: String { url.path(percentEncoded: false) }

    @discardableResult
    func make(for directory: String) throws(HostError) -> Bool {
        guard PathKey.plain(directory) == PathKey.plain(path) else { return false }
        do {
            try FileManager.default.createDirectory(
                at: url,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw .internal
        }
        return true
    }
}
