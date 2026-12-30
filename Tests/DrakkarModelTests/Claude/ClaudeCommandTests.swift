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
    func itReadsWithoutAskingOnlyFilesWhosePathsAreNothingElseInARule(_ profile: AgentLaunchProfile) throws {
        let files = ["/private/tmp/My Pastes/1/photo.jpg", "/tmp/фото.jpg"]
        let bad = [
            "/a),Bash(*),Read(/x", "/a/*", "/a/?", "/a/[b]", "/a/{b,c}", "/!a", "/a\\b", "/a\"b", "/a'b", "/a`b",
            "/a\tb",
            "/a\u{1B}b", "/a\u{202E}b", "/a\u{A0}b", "a", "",
        ]
        let settings = URL(filePath: "/files/settings.json")
        let written = ClaudeLaunchFiles(settings: settings, mcpConfig: settings, cleanSettings: settings)
        let request = AgentCommandRequest(
            session: .request(sessionID: "s1", prompt: "Look"),
            addedFolders: [],
            filesReadWithoutAsking: files + bad,
            profile: profile,
            flowFolders: [],
            files: AgentOwnValue(written),
            agentID: "pane-1",
            hookURL: "http://127.0.0.1:9/hook",
            token: "t0k"
        )
        let arguments = try ClaudeAgent().command(for: request).arguments
        let rules = files.flatMap { ["--allowedTools", "Read(/\($0))"] }
        #expect(arguments.suffix(8) == rules + ["--settings", "/files/settings.json", "--", "Look"])
        #expect(arguments.count { $0.hasPrefix("Read(") } == 2 && !arguments.contains { $0.contains("Bash") })
    }
}
