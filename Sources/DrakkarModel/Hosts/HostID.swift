/// The stable id of a host, one per machine: events are ordered by `(hostId, seq)`, and a project's place
/// names the machine by it.
package struct HostID: RawRepresentable, Codable, Hashable, Sendable {
    package let rawValue: String

    package init(rawValue: String) {
        self.rawValue = rawValue
    }
}
