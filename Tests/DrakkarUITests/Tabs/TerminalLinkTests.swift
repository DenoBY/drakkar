import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarUI

@Suite("A link clicked in a terminal opens a web page or a file on this Mac")
struct TerminalLinkTests {
    private let folder: URL
    private let link = TerminalLink(files: LocalMacFiles())

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent("shot.png"))
    }

    @Test("A web link opens as it is, other schemes do not")
    func web() {
        let web = link.url(for: "https://example.com/a", relativeTo: folder)
        #expect(web?.absoluteString == "https://example.com/a")
        #expect(link.url(for: "ssh://example.com", relativeTo: folder) == nil)
    }

    @Test("An absolute, file: or relative path opens the file it names")
    func paths() {
        let file = folder.appendingPathComponent("shot.png").standardizedFileURL
        #expect(link.url(for: file.path, relativeTo: URL(fileURLWithPath: "/")) == file)
        #expect(link.url(for: file.absoluteString, relativeTo: URL(fileURLWithPath: "/")) == file)
        #expect(link.url(for: "shot.png", relativeTo: folder) == file)
        #expect(link.url(for: "./shot.png", relativeTo: folder) == file)
    }

    @Test("A line and column after the path are dropped")
    func position() {
        let file = folder.appendingPathComponent("shot.png").standardizedFileURL
        #expect(link.url(for: "shot.png:12", relativeTo: folder) == file)
        #expect(link.url(for: "shot.png:12:4", relativeTo: folder) == file)
    }

    @Test("A path that ends a sentence opens without its punctuation")
    func sentence() {
        let file = folder.appendingPathComponent("shot.png").standardizedFileURL
        #expect(link.url(for: file.path + ".", relativeTo: URL(fileURLWithPath: "/")) == file)
        #expect(link.url(for: "shot.png:12.", relativeTo: folder) == file)
        #expect(link.url(for: "shot.png?!", relativeTo: folder) == file)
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
        #expect(link.url(for: "nope.png", relativeTo: folder) == nil)
        #expect(link.url(for: "/no/such/file", relativeTo: folder) == nil)
    }

    @Test("Apps, bundles, executables and files Terminal runs are shown in Finder, not opened")
    func runsWhenOpened() throws {
        let manager = FileManager.default
        let app = folder.appendingPathComponent("Tool.app")
        try manager.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let binary = folder.appendingPathComponent("build-it")
        try Data("#!/bin/sh\n".utf8).write(to: binary)
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        let symlink = folder.appendingPathComponent("link-to-binary")
        try manager.createSymbolicLink(at: symlink, withDestinationURL: binary)
        let launchingFiles = ["run.command", "run.tool", "Profile.terminal", "Setup.pkg", "Here.fileloc"]
            .map(folder.appendingPathComponent)
        for file in launchingFiles { try Data().write(to: file) }

        for url in [app, binary, symlink] + launchingFiles {
            #expect(link.runsWhenOpened(url), "\(url.lastPathComponent)")
        }
    }

    @Test("Documents, source files and folders open as they are")
    func opensDocuments() throws {
        let plainFolder = folder.appendingPathComponent("docs")
        try FileManager.default.createDirectory(at: plainFolder, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent("main.py"))

        for url in [folder.appendingPathComponent("shot.png"), folder.appendingPathComponent("main.py"), plainFolder] {
            #expect(!link.runsWhenOpened(url), "\(url.lastPathComponent)")
        }
        let web = try #require(URL(string: "https://example.com/Tool.app"))
        #expect(!link.runsWhenOpened(web))
    }

    @Test("Whether a path names a file, and what it is, comes from this Mac's files, not the disk directly")
    func readsThroughMacFiles() {
        let files = NamedMacFiles(paths: ["/srv/app/main.py"])
        let link = TerminalLink(files: files)
        let app = URL(fileURLWithPath: "/srv/app", isDirectory: true)
        #expect(link.url(for: "main.py:3", relativeTo: app) == app.appending(path: "main.py"))
        #expect(link.url(for: "shot.png", relativeTo: folder) == nil)
        #expect(!link.runsWhenOpened(URL(fileURLWithPath: "/srv/app/main.py")))
        #expect(link.runsWhenOpened(URL(fileURLWithPath: "/srv/app/Tool.app")))
    }
}

/// ``MacFiles`` that know only `paths`, each a plain file, and an app bundle at any path ending in `.app`.
private struct NamedMacFiles: MacFiles {
    let paths: Set<String>

    func existing(atPath path: String) -> URL? {
        paths.contains(path) ? URL(fileURLWithPath: path) : nil
    }

    func item(at url: URL, followingLinks: Bool) throws -> MacFileItem {
        let isApp = url.pathExtension == "app"
        guard isApp || paths.contains(url.path) else { throw CocoaError(.fileNoSuchFile) }
        return MacFileItem(
            url: url,
            isFolder: isApp,
            isExecutable: false,
            size: 0,
            typeIdentifier: isApp ? "com.apple.application-bundle" : "public.python-script"
        )
    }

    func contents(of url: URL) throws -> Data { Data() }
}
