import DrakkarModel
import DrakkarProtocol

struct GivenName: Sendable {
    let text: String

    init(_ name: String) throws(HostError) {
        guard name.utf8.count <= DeviceRights.longestName else { throw .refused(.tooLarge) }
        text = VisibleText.of(name.split { $0.isNewline || $0.isWhitespace }.joined(separator: " "))
        guard !text.isEmpty else { throw .refused(.emptyName) }
    }
}
