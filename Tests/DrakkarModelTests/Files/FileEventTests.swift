import DrakkarModel
import Foundation
import Testing

/// Which changes under a watched folder concern one of its files.
struct FileEventTests {
    private static let file = URL(filePath: "/var/folders/x/drakkar/connections.json")

    @Test("The file itself under either spelling of its folder, or a rescan, touches it; a lookalike does not")
    func touches() {
        #expect(FileEvent(path: "/var/folders/x/drakkar/connections.json", flags: .modified).touches(Self.file))
        #expect(FileEvent(path: "/private/var/folders/x/drakkar/connections.json", flags: .renamed).touches(Self.file))
        #expect(FileEvent(path: "/var/folders/x/drakkar", flags: .mustRescan).touches(Self.file))
        #expect(!FileEvent(path: "/var/folders/x/drakkar/old-connections.json", flags: .modified).touches(Self.file))
        #expect(!FileEvent(path: "/var/folders/x/drakkar/connections.json.lock", flags: .modified).touches(Self.file))
        #expect(!FileEvent(path: "/var/folders/x/drakkar/sub/connections.json", flags: .modified).touches(Self.file))
    }
}
