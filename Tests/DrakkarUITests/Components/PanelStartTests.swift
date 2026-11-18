import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Open panel start folder")
struct PanelStartTests {
    private let home = FileManager.default.homeDirectoryForCurrentUser

    @Test("A folder that is there is the start, a missing one its nearest folder above")
    func nearestFolder() throws {
        let temp = try TempFolder()
        let src = try temp.folder("shop/src")
        #expect(FinderPaths.panelStart(src) == src)
        #expect(FinderPaths.panelStart(src.appending(path: "gone/deeper", directoryHint: .isDirectory)) == src)
    }

    @Test("A server's path, with only / of it on this Mac, starts in the home folder, as nothing does")
    func homeFolder() {
        #expect(FinderPaths.panelStart(URL(filePath: "/root/projects/shop/", directoryHint: .isDirectory)) == home)
        #expect(FinderPaths.panelStart(nil) == home)
        #expect(FinderPaths.panelStart(besideFile: nil) == home)
        #expect(FinderPaths.panelStart(besideFile: "") == home)
        #expect(FinderPaths.panelStart(folderPath: " ") == home)
        #expect(FinderPaths.panelStart(folderPath: "~") == home)
    }

    @Test("A program's or sound's path starts in its folder, there or not")
    func besideFile() throws {
        let temp = try TempFolder()
        let bin = try temp.folder("bin")
        let program = bin.appending(path: "claude").path(percentEncoded: false)
        #expect(FinderPaths.panelStart(besideFile: program) == bin)
        let gone = bin.appending(path: "gone/claude").path(percentEncoded: false)
        #expect(FinderPaths.panelStart(besideFile: gone) == bin)
    }
}
