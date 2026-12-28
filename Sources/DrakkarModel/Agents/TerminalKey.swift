/// A key that may answer what a program asks in its terminal; one a newer host names still decodes.
package struct TerminalKey: RawRepresentable, Codable, Hashable, Sendable {
    package let rawValue: String

    package init(rawValue: String) {
        self.rawValue = rawValue
    }

    package static let enter = TerminalKey(rawValue: "enter")
    package static let escape = TerminalKey(rawValue: "escape")
    package static let controlC = TerminalKey(rawValue: "control-c")

    package static func digit(_ digit: Int) -> TerminalKey { TerminalKey(rawValue: String(digit)) }

    package var isText: Bool { Int(rawValue) != nil }
}
