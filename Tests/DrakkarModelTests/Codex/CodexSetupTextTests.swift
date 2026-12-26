import DrakkarModel
import Foundation
import Testing

@Suite("What a server's Codex prints as it is set up")
struct CodexSetupTextTests {
    private static let printed = """
        \n\u{1B}[90mOpenAI's command-line coding agent\u{1B}[0m

        1. Open this link in your browser and sign in to your account
           \u{1B}[94mhttps://auth.openai.com/codex/device\u{1B}[0m

        2. Enter this one-time code \u{1B}[90m(expires in 15 minutes)\u{1B}[0m
           \u{1B}[94mTEST-C0DE1\u{1B}[0m

        """

    @Test("The page, the code and its time are read once all are there")
    func code() throws {
        let told = try #require(CodexSignInText.deviceCode(in: Self.printed))
        #expect(told.page == "https://auth.openai.com/codex/device")
        #expect(told.code == "TEST-C0DE1")
        #expect(told.lifetime == .seconds(15 * 60))
        let half = try #require(Self.printed.range(of: "C0DE1"))
        #expect(CodexSignInText.deviceCode(in: String(Self.printed[..<half.lowerBound])) == nil)
    }

    @Test("A refusal of the machine is told from other failures, whose words hold no code")
    func failures() {
        #expect(
            CodexRunFailure("Error logging in: device code request failed with status 403 Forbidden") == .regionBlocked
        )
        #expect(CodexRunFailure("Error logging in: device auth timed out after 15 minutes") == nil)
        let words = CodexSignInText.failure(in: Self.printed + "Error for TEST-C0DE1\n")
        #expect(words.contains("Error for …") && !words.contains("C0DE1"))
    }

    @Test(
        "A sign-in is over when Codex says so, not when the network fails",
        arguments: [
            (
                "Your access token could not be refreshed because your refresh token was revoked. Please log out and sign in again.",
                true
            ),
            ("failed to fetch codex rate limits: 401 Unauthorized", true),
            ("failed to fetch codex rate limits: error sending request", false),
        ]
    )
    func signInIsOver(refusal: String, isOver: Bool) {
        #expect((CodexRunFailure(refusal) == .notSignedIn) == isOver)
    }

    @Test("Only AGENTS.md and the user's own skills go to a server, those of ~/.agents to its home")
    func instructions() {
        for path in ["AGENTS.md", "AGENTS.override.md", "skills/a/SKILL.md", ".agents/skills/a/SKILL.md"] {
            #expect(CodexInstructions.holds(path), "\(path)")
            #expect(CodexInstructions.liesInHome(path) == path.hasPrefix(".agents/"), "\(path)")
        }
        for path in [
            "auth.json", "config.toml", "skills", "skills/.system/a/SKILL.md", "skills/../auth.json", "/AGENTS.md",
            "sessions/a.jsonl", "skills/a/.DS_Store", "AGENTS.md/x", ".agents/skills", ".agents/skills/",
            ".agents/AGENTS.md", ".agents/skills/.system/a/SKILL.md", ".agents/skills/../../.ssh/config",
            ".agents/skills//a", ".agents/skills/a/.env",
        ] {
            #expect(!CodexInstructions.holds(path), "\(path)")
        }
    }

    @Test("The registry's digest reads as SHA-512 in hex, one of another kind as none")
    func digest() throws {
        let release = try JSONDecoder().decode(
            CodexRelease.self,
            from: Data(
                """
                {"version":"0.180.0-linux-x64","dist":{"tarball":"https://r/x.tgz",
                "integrity":"sha512-\(Data(repeating: 0x0F, count: 64).base64EncodedString())"}}
                """.utf8
            )
        )
        #expect(release.sha512 == String(repeating: "0f", count: 64))
        var other = release
        other.dist.integrity = "sha1-AAAA"
        #expect(other.sha512 == nil)
    }
}
