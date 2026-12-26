import DrakkarLocalFiles
import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// `secrets` and `tmp` lie side by side: Codex lets a denied folder win over a writable one inside it.
struct CodexRunFiles {
    let secrets: String
    let temporary: String
    let servers: [String: CodexRunServer]
    private(set) var variables: [String: String]
    private(set) var headerVariables: [String] = []

    init(
        servers: [AgentMCPServer],
        tools: [AgentHeadlessTool],
        place: AgentHeadlessPlace,
        variables run: [String: String]
    ) throws(AgentHeadlessRefusal) {
        secrets = PathText.appending("secrets", to: place.files)
        temporary = PathText.appending("tmp", to: place.files)
        for folder in [place.files, secrets, temporary] { try HeadlessAgentRuns.makeFolder(folder) }
        // zsh keeps its here-documents by a variable of its own.
        variables = ["TMPDIR": temporary, "TMPPREFIX": PathText.appending("zsh", to: temporary)]
        let named: [String: AgentMCPServer]
        do throws(MCPServerNameClash) {
            named = try AgentMCPServer.byNamePart(servers, agent: "codex")
        } catch {
            throw HeadlessAgentRuns.notWritten(error)
        }
        var described: [String: CodexRunServer] = [:]
        for (index, entry) in named.sorted(by: { $0.key < $1.key }).enumerated() {
            let allowed = Self.tools(of: entry.value.name, among: tools)
            guard !allowed.isEmpty else { continue }
            let start: CodexRunServer.Start
            switch entry.value.transport {
            case .stdio(let server):
                let script = PathText.appending("server-\(index)", to: secrets)
                let text = try CodexRunServer.script(for: server, environment: run)
                do throws(AgentFileFailure) {
                    try AgentFileFailure.write(Data(text.utf8), to: URL(filePath: script), mode: 0o700)
                } catch {
                    throw HeadlessAgentRuns.notWritten(error)
                }
                start = .script(script)
            case .http(let server):
                var names: [String: String] = [:]
                for (number, header) in server.headers.sorted(by: { $0.key < $1.key }).enumerated() {
                    let variable = "DRAKKAR_MCP_\(index)_\(number)"
                    names[header.key] = variable
                    variables[variable] = header.value
                    headerVariables.append(variable)
                }
                start = .url(server.url, headerVariables: names)
            }
            described[entry.key] = CodexRunServer(start: start, tools: allowed)
        }
        self.servers = described
    }

    private static func tools(of server: String, among tools: [AgentHeadlessTool]) -> [String] {
        tools.compactMap { tool in
            guard case .mcp(server, let name) = tool else { return nil }
            return name
        }
    }

    static func skills(ofAutomation folder: String) -> String? {
        let skills = PathText.appending(AgentHeadlessRequest.skillsFolderName, to: folder)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: skills)) ?? []
        let lines = names.sorted().compactMap { name -> String? in
            let path = PathText.appending(AutomationSkillFile.fileName, to: PathText.appending(name, to: skills))
            guard let data = try? StoredFile.read(URL(filePath: path)) else { return nil }
            let file = AutomationSkillFile(text: data.lossyUTF8)
            return "- \(file["name"].isEmpty ? name : file["name"]): \(file["description"]) (file: \(path))"
        }
        guard !lines.isEmpty else { return nil }
        return
            (["This automation has skills. Before you do what one of them covers, read its file and follow it."]
            + lines).joined(separator: "\n")
    }
}
