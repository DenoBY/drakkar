import Foundation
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

    @Test func idIsKeptWithTheMachineItWasMadeOn() throws {
        let id = try folder.hostID()
        #expect(try folder.hostID() == id)
        let kept = try String(contentsOfFile: idFile, encoding: .utf8)
        #expect(kept == "\(id.rawValue)\n\(HostFolder.machineID())\n")
    }

    @Test func homeSharedWithAnotherMachineGetsAnIDOfItsOwn() throws {
        let other = UUID().uuidString.lowercased()
        _ = try folder.subfolder("state")
        try "\(other)\nanother-machine\n".write(toFile: idFile, atomically: false, encoding: .utf8)
        let id = try folder.hostID()
        #expect(id.rawValue != other)
        #expect(try folder.hostID() == id)
    }

    @Test func fileThatHoldsNoIDIsRefused() throws {
        _ = try folder.subfolder("state")
        try "Not-A-UUID\n".write(toFile: idFile, atomically: false, encoding: .utf8)
        #expect(throws: HostFolderError.self) { try folder.hostID() }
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
