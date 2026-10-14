import Foundation
import Testing

@testable import DrakkarCore

@Suite("Language server catalog")
struct LanguageServerCatalogTests {
    private static let home = "/Users/me"

    private static func listings(
        user: LanguageServerConfigFile? = nil,
        found: [String: String] = [:]
    ) -> [LanguageServerListing] {
        let entries = LanguageServerCatalog.entries(builtIn: BuiltInLanguageServers.file, user: user)
        return LanguageServerCatalog.listings(LanguageServerScan(entries: entries, found: found, homeDirectory: home))
    }

    @Test("Every built-in server is listed, phpactor off and the rest not installed when nothing is found")
    func allBuiltIn() {
        let rows = Self.listings()
        #expect(rows.count == BuiltInLanguageServers.file.servers.count)
        #expect(rows.filter { $0.group == .off }.map(\.language) == ["php-phpactor"])
        #expect(rows.allSatisfy { $0.group != .installed })
    }

    @Test("Installed comes first, then Not installed, then Off; by name inside a group")
    func order() {
        let rows = Self.listings(found: [
            "python": "/opt/homebrew/bin/pyright-langserver", "go": "/Users/me/go/bin/gopls",
        ])
        #expect(rows.prefix(2).map(\.name) == ["Go", "Python"])
        #expect(rows[2].name == "Bash, Zsh")
        #expect(rows.last?.name == "PHP · phpactor")
        let notInstalled = rows.filter { $0.group == .notInstalled }.map(\.name)
        #expect(notInstalled == notInstalled.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
    }

    @Test("Status and detail: path with ~, install command, Xcode, the server that replaces an off one")
    func statusTexts() throws {
        let rows = Self.listings(found: ["go": "/Users/me/go/bin/gopls", "swift": "/usr/bin/xcrun"])
        let go = try #require(rows.first { $0.language == "go" })
        #expect(go.statusText == "Installed")
        #expect(go.detail == "~/go/bin/gopls")
        #expect(go.installCommand == nil)
        let swift = try #require(rows.first { $0.language == "swift" })
        #expect(swift.statusText == "Ships with Xcode")
        let python = try #require(rows.first { $0.language == "python" })
        #expect(python.statusText == "Not installed")
        #expect(python.detail == "brew install pyright")
        #expect(python.installCommand == "brew install pyright")
        let phpactor = try #require(rows.first { $0.language == "php-phpactor" })
        #expect(phpactor.statusText == "Off")
        #expect(phpactor.detail == "PHP uses intelephense; turn this one on in lsp.json")
        #expect(phpactor.installCommand == nil)
        let missingSwift = try #require(Self.listings().first { $0.language == "swift" })
        #expect(missingSwift.installCommand == "xcode-select --install")
    }

    @Test("The user's lsp.json changes a command, turns a server off and adds one")
    func userOverrides() throws {
        let user = LanguageServerConfigFile(servers: [
            "ruby": LanguageServerConfig(command: ["bundle", "exec", "ruby-lsp"]),
            "go": LanguageServerConfig(disabled: true),
            "python": LanguageServerConfig(roots: ["setup.py"]),
            "nim": LanguageServerConfig(extensions: [".nim"], command: ["nimlangserver"]),
        ])
        let rows = Self.listings(user: user)
        let ruby = try #require(rows.first { $0.language == "ruby" })
        #expect(ruby.commandText == "bundle exec ruby-lsp")
        #expect(ruby.fromUserFile)
        #expect(rows.first { $0.language == "python" }?.fromUserFile == false)
        let go = try #require(rows.first { $0.language == "go" })
        #expect(go.group == .off)
        #expect(go.detail == "Turn it on in lsp.json")
        let nim = try #require(rows.first { $0.language == "nim" })
        #expect(nim.name == "Nim")
        #expect(nim.fromUserFile)
        #expect(nim.detail == "nimlangserver is not on PATH")
        #expect(nim.installCommand == nil)
    }

    @Test("A file name among the extensions is capitalised")
    func extensionsText() throws {
        let docker = try #require(Self.listings().first { $0.language == "dockerfile" })
        #expect(docker.extensionsText == "Dockerfile .dockerfile")
    }

    @Test("Search matches name, extensions and command; empty groups go")
    func search() {
        let rows = Self.listings(found: ["python": "/opt/homebrew/bin/pyright-langserver"])
        #expect(LanguageServerCatalog.grouped(rows, matching: ".PYI").map(\.group) == [.installed])
        #expect(LanguageServerCatalog.grouped(rows, matching: "pyright").first?.rows.map(\.language) == ["python"])
        let php = LanguageServerCatalog.grouped(rows, matching: "php")
        #expect(php.map(\.group) == [.notInstalled, .off])
        #expect(LanguageServerCatalog.grouped(rows, matching: "nothing like this").isEmpty)
        #expect(LanguageServerCatalog.grouped(rows, matching: " ").flatMap(\.rows).count == rows.count)
    }

    @Test("The summary counts installed servers of those not off")
    func summary() {
        let rows = Self.listings(found: ["python": "/a/pyright-langserver", "go": "/a/gopls"])
        let total = rows.count - 1
        #expect(
            LanguageServerCatalog.summary(rows, onRequest: false)
                == "2 of \(total) installed · checked when this page opened"
        )
        #expect(LanguageServerCatalog.summary(rows, onRequest: true) == "Checked just now · 2 of \(total) installed")
    }
}
