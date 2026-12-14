#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// The time limits of flow lines go on the wire and into the host's files as seconds: `Duration`'s own coding is two
// 64-bit halves of attoseconds, which an event's payload (`JSONValue`, numbers as `Double`) would round, and a line
// whose limit changed would no longer read as its hook was written.
//
// `blocking` goes only when it is `once`: a host or a Mac of a version before it reads the line as it always did, and
// without it a line reads as `always`.

extension FlowRoleDone {
    private enum CodingKeys: String, CodingKey {
        case role, command, timeLimit
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            role: try container.decode(String.self, forKey: .role),
            command: try container.decode(String.self, forKey: .command),
            timeLimit: try container.decodeSeconds(forKey: .timeLimit)
        )
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(role, forKey: .role)
        try container.encode(command, forKey: .command)
        try container.encodeSeconds(timeLimit, forKey: .timeLimit)
    }
}

extension FlowCommand {
    private enum CodingKeys: String, CodingKey {
        case command, timeLimit
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            command: try container.decode(String.self, forKey: .command),
            timeLimit: try container.decodeSeconds(forKey: .timeLimit)
        )
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(command, forKey: .command)
        try container.encodeSeconds(timeLimit, forKey: .timeLimit)
    }
}

extension FlowToolCheck {
    private enum CodingKeys: String, CodingKey {
        case timing, tools, action, timeLimit, blocking
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            timing: try container.decode(Timing.self, forKey: .timing),
            tools: try container.decode(String.self, forKey: .tools),
            action: try container.decode(FlowCheckAction.self, forKey: .action),
            timeLimit: try container.decodeSeconds(forKey: .timeLimit),
            blocking: try container.decodeIfPresent(FlowBlocking.self, forKey: .blocking) ?? .always
        )
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(timing, forKey: .timing)
        try container.encode(tools, forKey: .tools)
        try container.encode(action, forKey: .action)
        try container.encodeSeconds(timeLimit, forKey: .timeLimit)
        try container.encodeBlocking(blocking, forKey: .blocking)
    }
}

extension FlowFinishCheck {
    private enum CodingKeys: String, CodingKey {
        case condition, action, timeLimit, blocking
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            condition: try container.decode(Condition.self, forKey: .condition),
            action: try container.decode(Action.self, forKey: .action),
            timeLimit: try container.decodeSeconds(forKey: .timeLimit),
            blocking: try container.decodeIfPresent(FlowBlocking.self, forKey: .blocking) ?? .always
        )
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(condition, forKey: .condition)
        try container.encode(action, forKey: .action)
        try container.encodeSeconds(timeLimit, forKey: .timeLimit)
        try container.encodeBlocking(blocking, forKey: .blocking)
    }
}

extension KeyedDecodingContainer {
    /// A duration kept as seconds, to the millisecond.
    fileprivate func decodeSeconds(forKey key: Key) throws -> Duration {
        let seconds = try decode(Double.self, forKey: key)
        guard let milliseconds = Int64(exactly: (seconds * 1000).rounded()) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "Seconds out of range")
        }
        return .milliseconds(milliseconds)
    }
}

extension KeyedEncodingContainer {
    fileprivate mutating func encodeBlocking(_ blocking: FlowBlocking, forKey key: Key) throws {
        if blocking != .always { try encode(blocking, forKey: key) }
    }

    /// Keeps `duration` as seconds, to the millisecond.
    fileprivate mutating func encodeSeconds(_ duration: Duration, forKey key: Key) throws {
        let milliseconds = duration.components.seconds * 1000 + duration.components.attoseconds / 1_000_000_000_000_000
        try encode(Double(milliseconds) / 1000, forKey: key)
    }
}
