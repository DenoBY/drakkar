package enum RelayRoom: Sendable, Hashable {
    case pair(RoomNumber)
    case code(RoomNumber)
}

package struct RelayAddress: Sendable, Hashable {
    package static let drakkar = RelayAddress(host: "relay.drakkar.run")

    /// What the entry signs: the name alone, without the port.
    package let host: String
    package let port: Int
    package let isSecure: Bool

    package init(host: String, port: Int = 443, isSecure: Bool = true) {
        self.host = host
        self.port = port
        self.isSecure = isSecure
    }

    package func path(to room: RelayRoom) -> String {
        switch room {
        case .pair(let number): "/v1/pair/\(number.hex)"
        case .code(let number): "/v1/code/\(number.hex)"
        }
    }

    package func url(of room: RelayRoom) -> String {
        "\(isSecure ? "wss" : "ws")://\(host):\(port)\(path(to: room))"
    }
}
