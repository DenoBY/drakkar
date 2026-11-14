import Foundation
import Testing

@testable import DrakkarUI

@Suite("The folder chosen for Find in files › Directory, relative to the searched copy")
struct FindInFilesFolderTests {
    private let root = URL(filePath: "/Users/me/shop", directoryHint: .isDirectory)

    @Test("A folder inside the copy gives its path from the copy's root")
    func inside() {
        let url = URL(filePath: "/Users/me/shop/Sources/DrakkarUI", directoryHint: .isDirectory)
        #expect(FindInFilesPanel.folder(url, in: root) == "Sources/DrakkarUI")
    }

    @Test("The copy's root itself gives an empty path")
    func rootItself() {
        #expect(FindInFilesPanel.folder(URL(filePath: "/Users/me/shop/"), in: root) == "")
    }

    @Test("A folder outside the copy, or beside it with the same prefix, gives nothing")
    func outside() {
        #expect(FindInFilesPanel.folder(URL(filePath: "/Users/me"), in: root) == nil)
        #expect(FindInFilesPanel.folder(URL(filePath: "/Users/me/shop-old/src"), in: root) == nil)
    }
}
