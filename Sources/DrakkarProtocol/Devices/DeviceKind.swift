import DrakkarModel

/// The device names itself, so a word this build does not know is kept and no refusal.
package struct DeviceKind: RawRepresentable, Codable, Hashable, Sendable {
    package let rawValue: String

    package init(rawValue: String) {
        self.rawValue = PlainLine(rawValue).text
    }

    package static let iPhone = DeviceKind(rawValue: "iPhone")
    package static let iPad = DeviceKind(rawValue: "iPad")

    package var word: String {
        [.iPhone, .iPad].contains(self) ? rawValue : "device"
    }
}
