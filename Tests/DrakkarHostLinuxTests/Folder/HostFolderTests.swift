import Foundation
import Glibc
import Testing

@testable import DrakkarHostLinux

/// `~/.drakkar-host` and the host id kept in it.
struct HostFolderTests {
    let home = FileManager.default.temporaryDirectory.appending(path: "hostfolder-" + UUID().uuidString)
    var folder: HostFolder { HostFolder(home: home.path) }
    var idFile: String { home.appending(path: ".drakkar-host/state/host-id").path }

    init() throws {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    @Test func idIsKeptWithTheMachineItWasMadeOn() async throws {
        let id = try await folder.hostID()
        #expect(try await folder.hostID() == id)
        let kept = try String(contentsOfFile: idFile, encoding: .utf8)
        #expect(kept == "\(id.rawValue)\n\(HostFolder.machineID())\n")
    }

    @Test func idWaitsForTheProcessThatHoldsItsLock() async throws {
        let state = try folder.subfolder("state")
        let held = try await HostFolder.lockWithoutBlocking(state + "/host-id.lock")
        let folder = folder
        let reading = Task { try await folder.hostID() }
        // Made by the one that holds the lock meanwhile: the waiting one reads it, whenever it first tried.
        let made = UUID().uuidString.lowercased()
        try "\(made)\n\(HostFolder.machineID())\n".write(toFile: idFile, atomically: false, encoding: .utf8)
        close(held)
        #expect(try await reading.value.rawValue == made)
    }

    @Test func aCancelledWaitForALockHeldElsewhereStops() async throws {
        let state = try folder.subfolder("state")
        let held = try await HostFolder.lockWithoutBlocking(state + "/host-id.lock")
        defer { close(held) }
        let waiting = Task { try await HostFolder.lockWithoutBlocking(state + "/host-id.lock") }
        waiting.cancel()
        await #expect(throws: HostFolderError.cancelled) { try await waiting.value }
    }

    @Test func homeSharedWithAnotherMachineGetsAnIDOfItsOwn() async throws {
        let other = UUID().uuidString.lowercased()
        _ = try folder.subfolder("state")
        try "\(other)\nanother-machine\n".write(toFile: idFile, atomically: false, encoding: .utf8)
        let id = try await folder.hostID()
        #expect(id.rawValue != other)
        #expect(try await folder.hostID() == id)
    }

    @Test func otherMachinesOfTheHomeAreTheirFoldersAndTheirMarksOfTheLastDay() throws {
        #expect(folder.otherMachineKeys().isEmpty)
        _ = try folder.machineFolder()
        let marks = try folder.subfolder("marks")
        let claudeMarks = try folder.subfolder("claude") + "/marks"
        try FileManager.default.createDirectory(atPath: claudeMarks, withIntermediateDirectories: true)
        try "".write(toFile: marks + "/0.1.0@" + folder.machineKey, atomically: false, encoding: .utf8)
        #expect(folder.otherMachineKeys().isEmpty)
        try FileManager.default.createDirectory(
            atPath: folder.path + "/machines/aaaa1111",
            withIntermediateDirectories: true
        )
        try "".write(toFile: claudeMarks + "/2.1.96-linux-x64@bbbb2222", atomically: false, encoding: .utf8)
        let old = marks + "/0.1.0@cccc3333"
        try "".write(toFile: old, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: Date.now.addingTimeInterval(-2 * 24 * 60 * 60)],
            ofItemAtPath: old
        )
        #expect(folder.otherMachineKeys() == ["aaaa1111", "bbbb2222"])
    }

    @Test func fileThatHoldsNoIDIsRefused() async throws {
        _ = try folder.subfolder("state")
        try "Not-A-UUID\n".write(toFile: idFile, atomically: false, encoding: .utf8)
        await #expect(throws: HostFolderError.self) { try await folder.hostID() }
    }

    @Test func folderThatIsALinkIsRefused() throws {
        let elsewhere = home.appending(path: "elsewhere")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: home.appending(path: ".drakkar-host").path,
            withDestinationPath: elsewhere.path
        )
        #expect(throws: HostFolderError.self) { try folder.subfolder("state") }
        #expect(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path).isEmpty)
    }
}
