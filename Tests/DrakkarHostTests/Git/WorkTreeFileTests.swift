import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// A conflicted file of the work tree as the host writes its resolution.
@Suite("Work tree file")
struct WorkTreeFileTests {
    private static let marked = Data("<<<<<<< ours\na\n=======\nb\n>>>>>>> theirs\n".utf8)

    @Test("A resolution takes the file's place whole, in its mode: another name of the old file still reads it")
    func resolutionTakesThePlace() throws {
        let folder = try TempFolder()
        let file = folder.url.appending(path: "a.sh")
        try Self.marked.write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o750], ofItemAtPath: file.path)
        let held = folder.url.appending(path: "held")
        try FileManager.default.linkItem(at: file, to: held)

        let replaced = try WorkTreeFile.replace(
            with: Data("b\n".utf8),
            expecting: Self.marked,
            at: file.path(percentEncoded: false)
        )

        #expect(replaced)
        #expect(try Data(contentsOf: file) == Data("b\n".utf8))
        #expect(try Data(contentsOf: held) == Self.marked)
        let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions]
        #expect((permissions as? NSNumber)?.intValue == 0o750)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path).sorted() == ["a.sh", "held"])
    }

    @Test("A file that changed since it was read is left as it is, nothing written beside it")
    func changedFileStays() throws {
        let folder = try TempFolder()
        let file = folder.url.appending(path: "a.txt")
        try Data("edited\n".utf8).write(to: file)

        let replaced = try WorkTreeFile.replace(
            with: Data("b\n".utf8),
            expecting: Self.marked,
            at: file.path(percentEncoded: false)
        )

        #expect(!replaced)
        #expect(try Data(contentsOf: file) == Data("edited\n".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path) == ["a.txt"])
    }
}
