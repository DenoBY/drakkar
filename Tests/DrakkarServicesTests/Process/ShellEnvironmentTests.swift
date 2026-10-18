import Foundation
import Testing

@testable import DrakkarServices

@Suite("ShellEnvironment")
struct ShellEnvironmentTests {
    private static let marker = "__M__"

    @Test("reads only the NUL-separated variables between the markers")
    func parsesBetweenMarkers() throws {
        var output = Data("Welcome, banner with = and \0 inside\n__M__".utf8)
        output.append(Data("HTTPS_PROXY=http://u:p@proxy:3128\0MULTI=line one\nline two\0EQ=a=b=c\0EMPTY=\0".utf8))
        output.append(Data("=nameless\0junk-without-equals\0".utf8))
        output.append(Data("__M__\nbye\n".utf8))

        let environment = try #require(ShellEnvironment.parse(output, marker: Self.marker))

        #expect(
            environment == [
                "HTTPS_PROXY": "http://u:p@proxy:3128",
                "MULTI": "line one\nline two",
                "EQ": "a=b=c",
                "EMPTY": "",
            ]
        )
    }

    @Test("an output without both markers gives no environment")
    func missingMarker() {
        #expect(ShellEnvironment.parse(Data("banner only".utf8), marker: Self.marker) == nil)
        #expect(ShellEnvironment.parse(Data("__M__A=1\0".utf8), marker: Self.marker) == nil)
    }

    @Test("shell values win, except the app's own variables and Claude Code session markers")
    func merges() {
        let app = [
            "PATH": "/usr/bin:/bin", "HOME": "/Users/x", "PWD": "/", "SHLVL": "0",
            "TERM_PROGRAM": "Apple_Terminal", "XPC_SERVICE_NAME": "app", "__CFBundleIdentifier": "dev.drakkar",
            "ONLY_APP": "1",
        ]
        let shell = [
            "PATH": "/opt/homebrew/bin:/usr/bin:/bin", "HOME": "/Users/x", "HTTPS_PROXY": "http://proxy:3128",
            "PWD": "/Users/x", "OLDPWD": "/tmp", "SHLVL": "2", "_": "/usr/bin/env",
            "TERM": "dumb", "TERM_PROGRAM": "zsh", "COLORTERM": "truecolor", "XPC_FLAGS": "0x0",
            "__CF_USER_TEXT_ENCODING": "0x1F5:0:0", ShellEnvironment.resolvingVariable: "1",
            "CLAUDECODE": "1", "CLAUDE_CODE_CHILD_SESSION": "1", "CLAUDE_CODE_USE_BEDROCK": "1",
        ]

        #expect(
            ShellEnvironment.merged(app: app, shell: shell) == [
                "PATH": "/opt/homebrew/bin:/usr/bin:/bin", "HOME": "/Users/x", "PWD": "/", "SHLVL": "0",
                "TERM_PROGRAM": "Apple_Terminal", "XPC_SERVICE_NAME": "app", "__CFBundleIdentifier": "dev.drakkar",
                "ONLY_APP": "1", "HTTPS_PROXY": "http://proxy:3128", "CLAUDE_CODE_USE_BEDROCK": "1",
            ]
        )
    }

    @Test("resolves .zprofile and .zshrc exports of a real zsh that prints banners")
    func resolvesRealShell() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "zdotdir-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try "export FROM_PROFILE=login\necho profile banner\n".write(
            to: folder.appending(path: ".zprofile"),
            atomically: true,
            encoding: .utf8
        )
        try """
        echo 'rc banner'; echo 'rc noise' >&2
        export HTTPS_PROXY='http://proxy.example:3128'
        export MULTI=$'one\\ntwo=three'
        """.write(to: folder.appending(path: ".zshrc"), atomically: true, encoding: .utf8)

        let environment = try #require(
            await ShellEnvironment.resolve(
                runner: SystemProcessRunner(environment: TestEnvironment.inherited),
                shell: "/bin/zsh",
                environment: ["ZDOTDIR": folder.path(percentEncoded: false)]
            )
        )

        #expect(environment["HTTPS_PROXY"] == "http://proxy.example:3128")
        #expect(environment["FROM_PROFILE"] == "login")
        #expect(environment["MULTI"] == "one\ntwo=three")
        #expect(environment[ShellEnvironment.resolvingVariable] == "1")
    }

    @Test("a shell that hangs is killed after the timeout")
    func timesOut() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "zdotdir-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try "sleep 30\n".write(to: folder.appending(path: ".zshrc"), atomically: true, encoding: .utf8)

        let environment = await ShellEnvironment.resolve(
            runner: SystemProcessRunner(environment: TestEnvironment.inherited),
            shell: "/bin/zsh",
            environment: ["ZDOTDIR": folder.path(percentEncoded: false)],
            timeout: .milliseconds(500)
        )

        #expect(environment == nil)
    }
}
