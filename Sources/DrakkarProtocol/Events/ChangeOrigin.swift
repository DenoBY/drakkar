package enum ChangeOrigin {
    package static func of(device: String, on connection: String) -> String { "\(device)/\(connection)" }

    static func isDevice(_ origin: String, on connection: String) -> Bool { origin.hasSuffix("/\(connection)") }
}
