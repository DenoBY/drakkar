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

    @Test(arguments: [AgentLaunchProfile.regular, .clean(permissionMode: .manual)])
    func itReadsTheFilesOfItsFirstMessageWithoutAsking(_ profile: AgentLaunchProfile) throws {
        let file = "/private/tmp/pastes/first_files/\(UUID().uuidString)/photo.jpg"
        let text = FirstFiles.text("See /etc/hosts\n/etc/first_files/x/hosts", naming: [file])
        let settings = URL(filePath: "/files/settings.json")
        let files = ClaudeLaunchFiles(settings: settings, mcpConfig: settings, cleanSettings: settings)
        let request = AgentCommandRequest(
            session: .request(sessionID: "s1", prompt: text),
            addedFolders: [],
            profile: profile,
            flowFolders: [],
            files: AgentOwnValue(files),
            agentID: "pane-1",
            hookURL: "http://127.0.0.1:9/hook",
            token: "t0k"
        )
        let arguments = try ClaudeAgent().command(for: request).arguments
        let rule = ["--allowedTools", "Read(/\(file))"]
        #expect(arguments.suffix(6) == rule + ["--settings", "/files/settings.json", "--", text])
        #expect(arguments.count { $0.hasPrefix("Read(") } == 1)
    }
}
