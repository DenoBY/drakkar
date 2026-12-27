package struct NewerServer: Hashable, Sendable {
    package var server: String
    package var mac: String

    package init(server: String, mac: String) {
        self.server = server
        self.mac = mac
    }

    package init?(among builds: [String], than build: String) {
        guard let newest = DrakkarBuild.newest(of: builds, newerThan: build) else { return nil }
        self.init(server: DrakkarBuild.version(of: newest), mac: DrakkarBuild.version(of: build))
    }

    package var versions: String { "This server runs Drakkar \(server), and this Mac has \(mac)." }

    package static let advice = "Update Drakkar on this Mac to use it."
    package static let action = "Update Drakkar…"
}
