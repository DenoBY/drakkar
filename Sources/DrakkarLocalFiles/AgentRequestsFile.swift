import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The agents' requests of one kind on disk, `{"requests": […], "version": 1}`.
///
/// It lies outside what an agent writes with its own tools, so no agent answers its own request.
package struct AgentRequestsFile<Change: AgentRequestChange>: Sendable {
    package let url: URL
    private let log: DrakkarLog
    private let isPrivate: Bool
    private let versions: any DataFileVersions.Type

    /// - Parameters:
    ///   - url: The file.
    ///   - log: Where a file that does not read is told.
    ///   - isPrivate: Whether only the user may read it.
    ///   - versions: The versions of the file, `nil` for a kind of request that has had only one.
    package init(url: URL, log: DrakkarLog, isPrivate: Bool = false, versions: (any DataFileVersions.Type)? = nil) {
        self.url = url
        self.log = log
        self.isPrivate = isPrivate
        self.versions = versions ?? AgentRequestsVersions.self
    }

    package func read() -> AgentRequests<Change> {
        let found = file.read()
        switch found {
        case .missing, .content: break
        case .newer(let version), .older(let version): log.error("Agents' requests of version \(version) not read")
        case .unreadable(let reason): log.error("Agents' requests not read", detail: reason)
        case .broken(let error): log.error("Broken agents' requests", error: error)
        }
        return AgentRequests(found.content?.requests ?? [])
    }

    /// Writes `requests`; a broken file is set aside first, and a newer Drakkar's is left as it is.
    package func write(_ requests: AgentRequests<Change>) throws(VersionedFileError) {
        let sorted = requests.bySubject.values.sorted { $0.id.uuidString < $1.id.uuidString }
        try file.replace(with: Stored(requests: sorted))
    }

    package func change(_ change: (inout AgentRequests<Change>) -> Void) throws(VersionedFileError) {
        let was = read()
        var changed = was
        change(&changed)
        if changed != was { try write(changed) }
    }

    package var file: VersionedFile<Stored> {
        file(versions)
    }

    private func file<Versions: DataFileVersions>(_ versions: Versions.Type) -> VersionedFile<Stored> {
        VersionedFile(
            url: url,
            versions: versions,
            mode: isPrivate ? 0o600 : nil,
            coding: .readable.dates(.secondsSince2001)
        )
    }

    package struct Stored: Codable, Sendable {
        var requests: [AgentRequest<Change>]
    }
}

private enum AgentRequestsVersions: Int, DataFileVersions {
    case v1 = 1

    static let kind = DataFileKind.userData

    func upgraded(_ file: JSONValue) -> JSONValue? {
        switch self {
        case .v1: nil
        }
    }
}
