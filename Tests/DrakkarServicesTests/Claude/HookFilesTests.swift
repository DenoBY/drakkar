import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

@Suite("Hook files")
struct HookFilesTests {
    private func endpoint() throws -> HookEndpoint {
        HookEndpoint(url: try #require(URL(string: "http://127.0.0.1:49152/hook")), token: "secret")
    }

    @Test("Hooks, MCP config and shim are written; the shim passes the MCP config")
    func all() throws {
        let temp = try TempFolder()
        let folder = AppSupportFolder(url: temp.url)
        let files = try MacAgentFiles.write(for: try endpoint(), in: folder, shim: ShellIntegration(folder: folder))
        #expect(files.settings == folder.file(HookSettings.fileName))
        #expect(files.mcpConfig == folder.file(MCPConfig.fileName))
        #expect(files.cleanSettings == folder.file(HookSettings.cleanFileName))
        let shim = try String(contentsOf: temp.url.appending(path: "bin/claude"), encoding: .utf8)
        #expect(shim.contains(MCPConfig.fileName))
        #expect(!shim.contains(HookSettings.cleanFileName))
    }

    @Test("Clean settings that cannot be written leave only them out")
    func cleanSettingsFail() throws {
        let temp = try TempFolder()
        // A folder squatting on the file's name makes the write fail.
        _ = try temp.folder(HookSettings.cleanFileName + "/inside")
        let folder = AppSupportFolder(url: temp.url)
        let files = try MacAgentFiles.write(for: try endpoint(), in: folder, shim: ShellIntegration(folder: folder))
        #expect(files.cleanSettings == nil)
        #expect(files.mcpConfig == folder.file(MCPConfig.fileName))
        #expect(FileManager.default.fileExists(atPath: files.settings.path(percentEncoded: false)))
    }

    @Test("The shim falls back to the claude installs of the home it is given, not the user's")
    func shimHome() throws {
        let temp = try TempFolder()
        let folder = AppSupportFolder(url: temp.url.appending(path: "support"))
        let home = temp.url.appending(path: "home", directoryHint: .isDirectory)
        _ = try MacAgentFiles.write(for: try endpoint(), in: folder, shim: ShellIntegration(folder: folder), home: home)
        let shim = try String(contentsOf: folder.url.appending(path: "bin/claude"), encoding: .utf8)
        #expect(shim.contains(FilePaths.plainPath(of: home) + "/.local/bin/claude"))
        let userHome = FilePaths.plainPath(of: FileManager.default.homeDirectoryForCurrentUser)
        #expect(!shim.contains(userHome + "/.local/bin/claude"))
    }

    @Test("An MCP config that cannot be written leaves the tools out; the hooks and the shim are still written")
    func mcpConfigFails() throws {
        let temp = try TempFolder()
        // A folder squatting on the file's name makes the write fail.
        _ = try temp.folder(MCPConfig.fileName + "/inside")
        let folder = AppSupportFolder(url: temp.url)
        let files = try MacAgentFiles.write(for: try endpoint(), in: folder, shim: ShellIntegration(folder: folder))
        #expect(files.mcpConfig == nil)
        #expect(FileManager.default.fileExists(atPath: files.settings.path(percentEncoded: false)))
        let shim = try String(contentsOf: temp.url.appending(path: "bin/claude"), encoding: .utf8)
        #expect(!shim.contains("--mcp-config"))
    }
}
