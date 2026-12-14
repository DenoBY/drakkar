import DrakkarCore
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@Suite("This Mac's files as the window reads them")
struct LocalMacFilesTests {
    @Test("An item tells its size, kind and whether it runs; a link is read as itself or as what it leads to")
    func items() throws {
        let folder = try TempFolder()
        let script = folder.url.appending(path: "build-it")
        try Data("#!/bin/sh\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let link = folder.url.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: script)
        let files = LocalMacFiles()

        let item = try files.item(at: script, followingLinks: false)
        #expect(item.size == 10)
        #expect(!item.isFolder)
        #expect(item.isExecutable)
        let followed = try files.item(at: link, followingLinks: true)
        #expect(followed.url.lastPathComponent == "build-it")
        #expect(followed.isExecutable)
        #expect(try files.item(at: folder.url, followingLinks: false).isFolder)
        #expect(try files.contents(of: script) == Data("#!/bin/sh\n".utf8))
        #expect(files.existing(atPath: script.path) == script.standardizedFileURL)
        let missing = folder.url.appending(path: "nope")
        #expect(files.existing(atPath: missing.path) == nil)
        #expect(throws: (any Error).self) { try files.item(at: missing, followingLinks: false) }
    }
}
