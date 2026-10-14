import AppKit
import DrakkarCore
import Testing

@testable import DrakkarUI

@MainActor
@Suite("File icons")
struct FileIconTests {
    @Test("Every type's SVG renders to a 16-point bitmap with visible pixels", arguments: FileType.allCases)
    func renders(type: FileType) throws {
        let image = try #require(FileIcon.image(type, scale: 2))
        #expect(image.size == NSSize(width: 16, height: 16))
        let bitmap = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        #expect(bitmap.width == 32)
        let data = try #require(bitmap.dataProvider?.data as Data?)
        #expect(data.contains { $0 != 0 })
    }

    @Test("Unknown files and folders keep their outline")
    func outlines() {
        #expect(FileIconContent(fileName: "model.stub") == .outline(.file))
        #expect(FileIconContent(fileName: "index.blade.php") == .type(.blade))
        #expect(FileIconContent.folder == .outline(.folder))
    }
}
