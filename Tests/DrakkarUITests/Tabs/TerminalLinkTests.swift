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
}
