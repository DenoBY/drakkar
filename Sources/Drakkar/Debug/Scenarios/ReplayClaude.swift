#if DEBUG
import DrakkarModel
import Foundation

/// Claude Code replayed for the films and pictures: `Scripts/replay-claude.py` with the turns of one of them, from
/// `Scripts/replay/`.
///
/// Each session plays what its turns file gives the folder and branch it runs in and sends the hooks a real one sends,
/// so every take is the same and nothing of the user's own Claude Code, account or instructions is in it.
enum ReplayClaude {
    /// The version of Claude Code it tells, `VERSION` of `Scripts/replay-claude.py`.
    static let version = "2.1.337"

    /// The scripts folder: the one of the scenarios' fake claude.
    static func scripts(s: ScenarioContext) throws -> URL {
        let fakeClaude = ProcessInfo.processInfo.environment["DRAKKAR_FAKE_CLAUDE"] ?? ""
        let folder = URL(filePath: fakeClaude).deletingLastPathComponent()
        let engine = folder.appending(path: "replay-claude.py").path(percentEncoded: false)
        try s.check(
            FileManager.default.fileExists(atPath: engine),
            "Scripts/replay-claude.py beside \(fakeClaude)",
            got: "no file"
        )
        return folder
    }

    /// Writes the program every claude of the run is, `Scripts/replay/<turns>.py` played with `variables`, and returns
    /// its path.
    static func program(turns: String, variables: [String: String], s: ScenarioContext) throws -> String {
        try program("replay-claude", turns: turns, variables: variables, s: s)
    }

    static func codexProgram(turns: String, s: ScenarioContext) throws -> String {
        try program("replay-codex", turns: turns, variables: [:], s: s)
    }

    private static func program(
        _ engine: String,
        turns: String,
        variables: [String: String],
        s: ScenarioContext
    ) throws -> String {
        let scripts = try scripts(s: s)
        let home = PathKey.plain(SiteShotsScenario.realHome)
        var all = variables
        all["REPLAY_CLAUDE_TURNS"] = scripts.appending(path: "replay/\(turns).py").path(percentEncoded: false)
        all["REPLAY_CLAUDE_HOME"] = home
        let exports = all.sorted { $0.key < $1.key }.map { "export \($0.key)=\(ShellQuote.quoted($0.value))" }
        let script = scripts.appending(path: "\(engine).py").path(percentEncoded: false)
        let lines = [
            "# login(1)'s \"Last login\" line goes before the agent draws.",
            #"[ -t 1 ] && printf '\033[2J\033[3J\033[H'"#,
            "exec /usr/bin/python3 -I \(ShellQuote.quoted(script)) \"$@\"",
            "",
        ]
        let program = (["#!/bin/sh"] + exports + lines).joined(separator: "\n")
        let file = s.root.url.appending(path: engine, directoryHint: .notDirectory)
        try Data(program.utf8).write(to: file)
        let path = file.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        return path
    }
}
#endif
