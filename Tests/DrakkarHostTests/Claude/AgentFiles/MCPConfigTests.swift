import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite("MCP config")
struct MCPConfigTests {
    private let address = HookAddress(
        hookURL: "http://127.0.0.1:49152/hook",
        mcpURL: "http://127.0.0.1:49152/mcp",
        token: "secret"
    )

    @Test("Drakkar's server is http at /mcp with env-interpolated headers and no secret")
    func json() throws {
        let data = MCPConfig.json(for: address)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let servers = try #require(object["mcpServers"] as? [String: Any])
        #expect(Array(servers.keys) == ["drakkar"])
        let server = try #require(servers["drakkar"] as? [String: Any])
        #expect(server["type"] as? String == "http")
        #expect(server["url"] as? String == "http://127.0.0.1:49152/mcp")
        #expect(
            server["headers"] as? [String: String] == [
                "X-Drakkar-Token": "${DRAKKAR_TOKEN}",
                "X-Drakkar-Agent": "${DRAKKAR_AGENT_ID}",
                "X-Drakkar-Agent-Kind": "claude",
            ]
        )
        // An HTTP server's calls are dropped after 5 silent minutes otherwise.
        #expect(server["timeout"] as? Int == 1_800_000)
        #expect(String(bytes: data, encoding: .utf8)?.contains("secret") == false)
    }

    @Test("The file is written owner-only into the Application Support folder")
    func writesFile() throws {
        let folder = try TempFolder()
        let file = try MCPConfig.write(for: address, in: folder.url)
        #expect(file.lastPathComponent == "claude-mcp.json")
        #expect(try Data(contentsOf: file) == MCPConfig.json(for: address))
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }

    @Test("A file others could read is replaced by an owner-only one, with nothing left beside it")
    func replacesReadableFile() throws {
        let folder = try TempFolder()
        let old = try folder.write("{}", to: "claude-mcp.json")
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: old.path(percentEncoded: false))
        let file = try MCPConfig.write(for: address, in: folder.url)
        #expect(try Data(contentsOf: file) == MCPConfig.json(for: address))
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: folder.url.path(percentEncoded: false)) == [
                file.lastPathComponent
            ]
        )
    }
}
