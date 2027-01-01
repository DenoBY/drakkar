package struct PushReply: Sendable, Hashable, Decodable {
    package struct Result: RawRepresentable, Sendable, Hashable, Decodable {
        package let rawValue: String

        package init(rawValue: String) {
            self.rawValue = rawValue
        }

        package static let sent = Result(rawValue: "sent")
        /// The device has no notifications, or the app is gone from it.
        package static let noToken = Result(rawValue: "no-token")
        package static let later = Result(rawValue: "later")
        package static let refused = Result(rawValue: "refused")
        package static let unavailable = Result(rawValue: "unavailable")
        /// Comes in a message of its own, before or after ``sent`` and even after ``later``: the device put it before the user.
        package static let shown = Result(rawValue: "shown")
    }

    package let channel: ChannelNumber
    package let result: Result

    package init(channel: ChannelNumber, result: Result) {
        self.channel = channel
        self.result = result
    }
}

package struct PushToken: Sendable, Hashable {
    package enum Environment: String, Sendable, Hashable, Encodable {
        case production, sandbox
    }

    /// Apple's token in lower-case hex; its length is Apple's to change.
    package let hex: String
    package let environment: Environment

    package init(_ bytes: some Sequence<UInt8>, environment: Environment) {
        hex = Hex.text(of: bytes)
        self.environment = environment
    }
}
