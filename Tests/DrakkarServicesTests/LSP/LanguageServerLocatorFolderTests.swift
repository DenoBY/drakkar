import Foundation
import Testing

@testable import DrakkarServices

@Suite("Language server locator of a launch in its own folder")
struct LanguageServerLocatorFolderTests {
    private let folder = AppSupportFolder(url: URL(filePath: "/tmp/ds-test/support", directoryHint: .isDirectory))
    private let home = URL(filePath: "/tmp/ds-test/home", directoryHint: .isDirectory)

    @Test("lsp.json and the caches are inside the data folder, never the user's Library")
    func filesInsideTheFolder() {
        let locator = LanguageServerLocator.inside(folder, home: home)
        #expect(locator.userConfigPath == "/tmp/ds-test/support/lsp.json")
        #expect(locator.cacheDirectory.hasPrefix("/tmp/ds-test/support/"))
        #expect(!locator.userConfigPath.contains("/Library/"))
        #expect(!locator.cacheDirectory.contains("/Library/"))
    }

    @Test("~ in a server's path is the launch's home, spelled without a trailing slash")
    func homeIsTheLaunchHome() {
        let locator = LanguageServerLocator.inside(folder, home: home)
        #expect(locator.homeDirectory == "/tmp/ds-test/home")
        #expect(locator.executable(named: "~/no-such-server") == nil)
    }
}
