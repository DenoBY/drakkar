import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

@Suite("Language server locator of a launch in its own folder")
struct LanguageServerLocatorFolderTests {
    @Test("lsp.json and the caches are inside the data folder, spelled as standard() spells them")
    func filesInsideTheFolder() {
        let folder = AppSupportFolder(url: URL(filePath: "/tmp/ds-test/support", directoryHint: .isDirectory))
        let home = URL(filePath: "/tmp/ds-test/home", directoryHint: .isDirectory)
        let locator = LanguageServerLocator.inside(folder, home: home)
        #expect(locator.userConfigPath == "/tmp/ds-test/support/lsp.json")
        #expect(locator.cacheDirectory == "/tmp/ds-test/support/Caches/lsp")
    }

    @Test("~ is the launch's home: a server in its ~/.local/bin is found there, by name and by path")
    func homeIsTheLaunchHome() async throws {
        let temp = try TempFolder()
        let home = try temp.folder("home")
        let bin = try temp.folder("home/.local/bin")
        let server = bin.appending(path: "fake-language-server")
        try Data("#!/bin/sh\n".utf8).write(to: server)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: server.path(percentEncoded: false)
        )
        let locator = LanguageServerLocator.inside(
            AppSupportFolder(url: temp.url.appending(path: "support")),
            home: home
        )
        #expect(locator.homeDirectory == FilePaths.plainPath(of: home))
        // Only the home's runtime folders, not the test's PATH, can hold it.
        let host = ThisMacLanguageServers(
            home: locator.homeDirectory,
            cacheFolder: locator.cacheDirectory,
            environment: ["PATH": "/usr/bin:/bin"]
        )
        let (machine, _) = try await host.connect()
        let expected = FilePaths.plainPath(of: home) + "/.local/bin/fake-language-server"
        let found = try await machine.find(["fake-language-server", "~/.local/bin/fake-language-server"])
        #expect(found.programs["fake-language-server"] == expected)
        #expect(found.programs["~/.local/bin/fake-language-server"] == expected)
        #expect(found.home == locator.homeDirectory)
        #expect(found.cacheFolder == locator.cacheDirectory)
    }
}
