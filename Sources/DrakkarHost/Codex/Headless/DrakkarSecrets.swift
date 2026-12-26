import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

enum DrakkarSecrets {
    /// Codex lets a denied folder win over a writable one inside it: a folder with the run's own in it can't be denied
    /// whole.
    static func hidden(_ folders: [URL], besides place: AgentHeadlessPlace) -> [String] {
        let own = [place.folder, place.files, place.project].compactMap(\.self)
        return folders.map(PathKey.real(_:)).flatMap { beside($0, own) }
    }

    private static func beside(_ path: String, _ own: [String]) -> [String] {
        if own.contains(where: { PathKey.isWithin(path, $0) }) { return [] }
        guard own.contains(where: { PathKey.isWithin($0, path) }) else { return [path] }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
        return names.sorted().flatMap { beside(PathText.appending($0, to: path), own) }
    }
}
