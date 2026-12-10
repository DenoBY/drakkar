import Foundation
import Testing

@testable import DrakkarUI

@Suite("A link clicked in a terminal opens a web page or a file on this Mac")
struct TerminalLinkTests {
    private let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent("shot.png"))
    }

    @Test("A web link opens as it is, other schemes do not")
    func web() {
        let web = TerminalLink.url(for: "https://example.com/a", relativeTo: folder)
        #expect(web?.absoluteString == "https://example.com/a")
        #expect(TerminalLink.url(for: "ssh://example.com", relativeTo: folder) == nil)
    }

    @Test("An absolute, file: or relative path opens the file it names")
    func paths() {
        let file = folder.appendingPathComponent("shot.png").standardizedFileURL
        #expect(TerminalLink.url(for: file.path, relativeTo: URL(fileURLWithPath: "/")) == file)
        #expect(TerminalLink.url(for: file.absoluteString, relativeTo: URL(fileURLWithPath: "/")) == file)
        #expect(TerminalLink.url(for: "shot.png", relativeTo: folder) == file)
        #expect(TerminalLink.url(for: "./shot.png", relativeTo: folder) == file)
    }

    @Test("A line and column after the path are dropped")
    func position() {
        let file = folder.appendingPathComponent("shot.png").standardizedFileURL
        #expect(TerminalLink.url(for: "shot.png:12", relativeTo: folder) == file)
        #expect(TerminalLink.url(for: "shot.png:12:4", relativeTo: folder) == file)
    }

    @Test("A path that ends a sentence opens without its punctuation")
    func sentence() {
        let file = folder.appendingPathComponent("shot.png").standardizedFileURL
        #expect(TerminalLink.url(for: file.path + ".", relativeTo: URL(fileURLWithPath: "/")) == file)
        #expect(TerminalLink.url(for: "shot.png:12.", relativeTo: folder) == file)
        #expect(TerminalLink.url(for: "shot.png?!", relativeTo: folder) == file)
    }

    @Test("A server's terminal opens only web pages, never a file of this Mac")
    func server() {
        let file = folder.appendingPathComponent("shot.png").standardizedFileURL
        #expect(TerminalLink.webURL(for: "https://example.com/a")?.absoluteString == "https://example.com/a")
        #expect(TerminalLink.webURL(for: file.path) == nil)
        #expect(TerminalLink.webURL(for: file.absoluteString) == nil)
        #expect(TerminalLink.webURL(for: "ssh://example.com") == nil)
    }

    @Test("A path to nothing opens nothing")
    func missing() {
        #expect(TerminalLink.url(for: "nope.png", relativeTo: folder) == nil)
        #expect(TerminalLink.url(for: "/no/such/file", relativeTo: folder) == nil)
    }

    @Test("Apps, bundles, executables and files Terminal runs are shown in Finder, not opened")
    func runsWhenOpened() throws {
        let manager = FileManager.default
        let app = folder.appendingPathComponent("Tool.app")
        try manager.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let binary = folder.appendingPathComponent("build-it")
        try Data("#!/bin/sh\n".utf8).write(to: binary)
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        let link = folder.appendingPathComponent("link-to-binary")
        try manager.createSymbolicLink(at: link, withDestinationURL: binary)
        let launchingFiles = ["run.command", "run.tool", "Profile.terminal", "Setup.pkg", "Here.fileloc"]
            .map(folder.appendingPathComponent)
        for file in launchingFiles { try Data().write(to: file) }

        for url in [app, binary, link] + launchingFiles {
            #expect(TerminalLink.runsWhenOpened(url), "\(url.lastPathComponent)")
        }
    }

    @Test("Documents, source files and folders open as they are")
    func opensDocuments() throws {
        let plainFolder = folder.appendingPathComponent("docs")
        try FileManager.default.createDirectory(at: plainFolder, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent("main.py"))

        for url in [folder.appendingPathComponent("shot.png"), folder.appendingPathComponent("main.py"), plainFolder] {
            #expect(!TerminalLink.runsWhenOpened(url), "\(url.lastPathComponent)")
        }
        let web = try #require(URL(string: "https://example.com/Tool.app"))
        #expect(!TerminalLink.runsWhenOpened(web))
    }
}
