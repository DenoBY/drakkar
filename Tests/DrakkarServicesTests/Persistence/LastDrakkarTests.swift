import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

@Suite("The last Drakkar launched on a data folder")
struct LastDrakkarTests {
    @Test("A folder no Drakkar recorded stops nothing; a recorded version stops only older ones")
    func recorded() throws {
        let folder = try TempFolder()
        let last = LastDrakkar(folder: AppSupportFolder(url: folder.url))
        #expect(!last.isNewer(than: "0.1.2"))
        last.record("0.1.2")
        #expect(last.isNewer(than: "0.1.1"))
        #expect(!last.isNewer(than: "0.1.2"))
        #expect(!last.isNewer(than: "0.1.3"))
    }

    @Test("An older Drakkar's launch leaves the newer version recorded")
    func olderLeavesNewer() throws {
        let folder = try TempFolder()
        let last = LastDrakkar(folder: AppSupportFolder(url: folder.url))
        last.record("0.1.10")
        last.record("0.1.9")
        #expect(last.isNewer(than: "0.1.9"))
        #expect(!last.isNewer(than: "0.1.10"))
    }

    @Test("Versions compare number by number")
    func numericOrder() {
        #expect(LastDrakkar.isNewer("0.1.10", than: "0.1.9"))
        #expect(LastDrakkar.isNewer("1.0.0", than: "0.9.9"))
        #expect(!LastDrakkar.isNewer("0.4.0", than: "0.4.0"))
    }

    @Test("A file this Drakkar does not read is a newer one's; a broken one stops nothing and is set aside")
    func unreadFiles() throws {
        let folder = try TempFolder()
        let file = folder.url.appending(path: LastDrakkar.fileName)
        let last = LastDrakkar(folder: AppSupportFolder(url: folder.url))
        try Data(#"{"version":2,"drakkar":"0.9.0","more":1}"#.utf8).write(to: file)
        #expect(last.isNewer(than: "0.4.0"))
        try Data("not json".utf8).write(to: file)
        #expect(!last.isNewer(than: "0.4.0"))
        last.record("0.4.0")
        #expect(last.isNewer(than: "0.3.0"))
        let broken = folder.url.appending(path: "last-drakkar.broken.json").path(percentEncoded: false)
        #expect(FileManager.default.fileExists(atPath: broken))
    }
}
