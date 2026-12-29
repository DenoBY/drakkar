import DrakkarModel
import Foundation
import Testing

@Suite struct ClaudeCommandTests {
    @Test(arguments: [("haiku", ["--model", "haiku"]), ("--bare", []), ("", [])])
    func aChosenModelIsNeverAnOption(_ model: String, _ words: [String]) throws {
        let settings = URL(filePath: "/files/settings.json")
        var request = AgentCommandRequest(
            session: .request(sessionID: "s1", prompt: "Hi"),
            addedFolders: ["/other"],
            profile: .regular,
            flowFolders: [],
            files: AgentOwnValue(ClaudeLaunchFiles(settings: settings, mcpConfig: nil, cleanSettings: nil)),
            agentID: "pane-1",
            hookURL: "http://127.0.0.1:9/hook",
            token: "t0k"
        )
        let plain = try ClaudeAgent().command(for: request).arguments
        request.model = model
        let chosen = try ClaudeAgent().command(for: request).arguments
        let place = try #require(plain.firstIndex(of: "--add-dir"))
        #expect(chosen == plain[..<place] + words + plain[place...])
    }
}
