import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarRemote

/// Delete Drakkar's files of Remove machine, run by `/bin/sh` in a home of its own: the whole `~/.drakkar-host`, or
/// only this server's part of it on a home other servers share.
struct HostCommandsTests {
    let home: TempFolder
    let build = "0.1.0+1842"
    let own = "0a1b2c3d"
    let other = "9f8e7d6c"
    let unit = ".config/systemd/user/drakkar-host@.service"
    let wanted = ".config/systemd/user/default.target.wants/drakkar-host@0.1.0\\x2b1842.service"

    init() throws {
        home = try TempFolder()
        // The build's binary tells the server's key, as `drakkar-host machine-key` does.
        let program = try home.write("#!/bin/sh\necho \(own)\n", to: ".drakkar-host/bin/\(build)/drakkar-host")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        for path in [
            "machines/\(own)/state/inbox.json", "state/host-id", "secrets/claude-token.json", "marks/\(build)@\(own)",
            "claude/marks/2.1.96-linux-x64@\(own)",
        ] {
            try home.write("x", to: ".drakkar-host/" + path)
        }
        try home.write("[Unit]", to: unit)
        try home.write("[Unit]", to: wanted)
    }

    @Test func homeOfItsOwnLosesTheWholeFolderAndTheUnit() async throws {
        #expect(try await remove() == HostCommands.removedLine)
        #expect(!exists(".drakkar-host"))
        #expect(!exists(unit) && !exists(wanted))
    }

    @Test func homeSharedByAnotherMachinesFolderLosesOnlyThisServersPart() async throws {
        try home.write("x", to: ".drakkar-host/machines/\(other)/state/inbox.json")
        try home.write("x", to: ".drakkar-host/marks/\(build)@\(other)")
        #expect(try await remove() == HostCommands.removedLine)
        #expect(!exists(".drakkar-host/machines/\(own)"))
        #expect(!exists(".drakkar-host/marks/\(build)@\(own)"))
        #expect(!exists(".drakkar-host/claude/marks/2.1.96-linux-x64@\(own)"))
        for kept in [
            "machines/\(other)/state/inbox.json", "marks/\(build)@\(other)", "state/host-id",
            "secrets/claude-token.json", "bin/\(build)/drakkar-host",
        ] {
            #expect(exists(".drakkar-host/" + kept), "\(kept)")
        }
        #expect(exists(unit) && exists(wanted))
    }

    @Test func freshMarkOfAnotherMachineSharesTheHomeAnOldOneDoesNot() async throws {
        try home.write("x", to: ".drakkar-host/claude/marks/2.1.96-linux-x64@\(other)")
        #expect(try await remove() == HostCommands.removedLine)
        #expect(exists(".drakkar-host/state/host-id") && !exists(".drakkar-host/machines/\(own)"))

        let old = try HostCommandsTests()
        let stale = try old.home.write("x", to: ".drakkar-host/marks/\(build)@\(other)")
        try FileManager.default.setAttributes(
            [.modificationDate: Date.now.addingTimeInterval(-2 * 24 * 60 * 60)],
            ofItemAtPath: stale.path
        )
        #expect(try await old.remove() == HostCommands.removedLine)
        #expect(!old.exists(".drakkar-host"))
    }

    @Test func sharedHomeWithoutThisServersKeyStaysWhole() async throws {
        try FileManager.default.removeItem(at: home.url.appending(path: ".drakkar-host/bin"))
        try home.write("x", to: ".drakkar-host/machines/\(other)/state/inbox.json")
        #expect(try await remove() == HostCommands.sharedLine)
        #expect(exists(".drakkar-host/machines/\(own)") && exists(".drakkar-host/machines/\(other)"))
        #expect(exists(unit))
    }

    @Test func homeWithoutThisServersKeyStaysWholeEvenWithOneMachinesPart() async throws {
        try FileManager.default.removeItem(at: home.url.appending(path: ".drakkar-host/bin"))
        // The one part may be another server's: without its own key, the server cannot tell.
        #expect(try await remove() == HostCommands.sharedLine)
        #expect(exists(".drakkar-host/machines/\(own)") && exists(".drakkar-host/state/host-id"))
        #expect(exists(unit))
    }

    @Test func scriptCountsAndRemovesMarksInEveryFolderOfMarks() {
        let script = HostCommands.removeScript
        for folder in ["marks", "claude/marks", "codex/marks"] {
            let find = script.split(separator: "\n").first { $0.contains("find ") }
            #expect(find?.contains(#" "$root/\#(folder)" "#) == true, "\(folder)")
            let remove = script.split(separator: ";").first { $0.contains("rm -f ") }
            #expect(remove?.contains(#" "$root"/\#(folder)/*@"$key""#) == true, "\(folder)")
        }
    }

    @Test func buildThatNamesNoFolderIsRefused() {
        #expect(throws: RemoteCommandError.self) { try HostCommands.removeFolder(build: "../x") }
    }

    /// Runs the removal's command line as the server's shell would, without waiting for processes.
    ///
    /// - Returns: The last line it printed.
    func remove() async throws -> String {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-c", try HostCommands.removeFolder(build: build, waiting: 0).line]
        process.environment = [
            "HOME": home.url.path(percentEncoded: false), "PATH": "/usr/bin:/bin",
            "XDG_CONFIG_HOME": home.url.appending(path: ".config").path(percentEncoded: false),
        ]
        let output = Pipe()
        process.standardOutput = output
        let printed = try await runToEnd(process)
        let text = String(bytes: printed, encoding: .utf8) ?? ""
        return text.split(separator: "\n").last.map(String.init) ?? ""
    }

    func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: home.url.appending(path: path).path(percentEncoded: false))
    }
}
