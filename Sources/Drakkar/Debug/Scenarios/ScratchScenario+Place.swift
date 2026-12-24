#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

extension ScratchScenario {
    /// What the transcript of a session of the history asks, which titles it.
    static let oldTitle = "Flush DNS cache on macOS"

    /// Writes a transcript of `session` as Claude Code does: one compact JSON record a line, in the folder it keeps
    /// the sessions of `folder` in, last written `age` ago.
    static func writeTranscript(
        session: String,
        in folder: URL,
        age: Duration = .seconds(3_600),
        s: ScenarioContext
    ) throws {
        // As given: resolving symlinks would drop the /private of a path as git prints it.
        let path = PathKey.plain(folder)
        let transcripts = s.root.home.appending(
            path: "claude/projects/\(ProjectFolderName.encode(path))",
            directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(at: transcripts, withIntermediateDirectories: true)
        let time = Date.now.addingTimeInterval(-Double(age.components.seconds)).ISO8601Format()
        let records: [[String: Any]] = [
            [
                "type": "user", "uuid": "u-\(session)", "parentUuid": NSNull(), "sessionId": session,
                "timestamp": time, "cwd": path, "entrypoint": "cli", "gitBranch": "main",
                "message": ["role": "user", "content": oldTitle],
            ],
            [
                "type": "assistant", "uuid": "a-\(session)", "parentUuid": "u-\(session)", "sessionId": session,
                "timestamp": time, "cwd": path, "gitBranch": "main",
                "message": ["role": "assistant", "type": "message", "content": [["type": "text", "text": "Done."]]],
            ],
        ]
        var file = Data()
        for record in records {
            file.append(try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]))
            file.append(Data("\n".utf8))
        }
        try file.write(to: transcripts.appending(path: "\(session).jsonl"))
    }

    // MARK: - Place and size

    /// The frame the user gives the window outlives hiding; at its smallest all its controls fit.
    ///
    /// The frame comes from `prepare`: only the system moves a window.
    static func placeAndSize(_ run: ScratchRun) async throws {
        let (s, window) = (run.s, run.scratchWindow)
        let start = window.frame
        let frame = NSRect(
            x: start.minX - 60,
            y: start.minY - 40,
            width: start.width - 100,
            height: start.height - 60
        )
        try await s.prepare("The user moves the window and makes it smaller") {
            window.setFrame(frame, display: true)
        }
        await s.shot("moved-and-resized", of: window)

        try await s.step("Click red") {
            try run.clickRed()
        } expect: {
            try run.requireHidden()
        }
        try await s.step("Press ⌘J: in the same place at the same size") {
            try s.user.press("j", .command, in: run.window)
        } expect: {
            try run.requireOpen()
            try run.requireFrame(frame)
            try s.requireTyping(into: try run.agent(), in: window)
        }

        try await s.useSmallestWindow(window)
        try await s.step("Look at the window at its smallest: the tab, + and the history whole, room to drag it by") {
        } expect: {
            try run.requireHeaderFits()
        }
        await s.shot("smallest", of: window)
        try await s.prepare("The user makes the window large again") {
            window.setFrame(start, display: true)
        }
        try await s.step("Look at the window: the frame is kept") {
        } expect: {
            try run.requireFrame(start)
        }
    }
}
#endif
