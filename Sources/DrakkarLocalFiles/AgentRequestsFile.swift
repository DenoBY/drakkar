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

    package init(url: URL, log: DrakkarLog, isPrivate: Bool = false) {
        self.url = url
        self.log = log
        self.isPrivate = isPrivate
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

    @discardableResult
    package func change(_ change: (inout AgentRequests<Change>) -> Void) throws(VersionedFileError)
        -> AgentRequests<Change>
    {
        let was = read()
        var changed = was
        change(&changed)
        if changed != was { try write(changed) }
        return changed
    }

    package var file: VersionedFile<Stored> {
        VersionedFile(url: url, versions: AgentRequestsVersions.self, mode: isPrivate ? 0o600 : nil)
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
