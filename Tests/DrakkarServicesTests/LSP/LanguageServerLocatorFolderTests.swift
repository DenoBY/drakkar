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
    func homeIsTheLaunchHome() throws {
        let temp = try TempFolder()
        let home = try temp.folder("home")
        let bin = try temp.folder("home/.local/bin")
        let server = bin.appending(path: "fake-language-server")
        try Data("#!/bin/sh\n".utf8).write(to: server)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: server.path(percentEncoded: false)
        )
        var locator = LanguageServerLocator.inside(
            AppSupportFolder(url: temp.url.appending(path: "support")),
            home: home
        )
        // Only the home's runtime folders, not the test's PATH, can hold it.
        locator.environment["PATH"] = "/usr/bin:/bin"
        let expected = ClaudeHome.plainPath(of: home) + "/.local/bin/fake-language-server"
        #expect(locator.homeDirectory == ClaudeHome.plainPath(of: home))
        #expect(locator.executable(named: "fake-language-server") == expected)
        #expect(locator.executable(named: "~/.local/bin/fake-language-server") == expected)
    }
}
