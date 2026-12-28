import DrakkarLink
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite(.hangGuard)
struct ServerDevicesCommandTests {
    private let folder: TempFolder
    private let files: ServerDeviceFiles
    private let one = String(repeating: "1a", count: 32)
    private let two = String(repeating: "2b", count: 32)

    init() throws {
        folder = try TempFolder()
        files = ServerDeviceFiles(folder: folder.url)
    }

    private func run(_ arguments: String...) async throws -> ServerDeviceKeys? {
        try await #require(ServerDevicesCommand(arguments: arguments)).run(in: files)
    }

    private var owners: [String] {
        get throws { try files.macs().map(\.owner.hex) }
    }

    private func path(_ name: String) -> String { folder.url.appending(path: name).path(percentEncoded: false) }

    private func mode(_ name: String) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: path(name))[.posixPermissions] as? Int
    }

    @Test func firstRunMakesTheKeysAndTheNextOnesKeepThem() async throws {
        #expect(try files.identity() == nil && owners.isEmpty)
        let keys = try #require(try await run("--owner", one))
        let kept = try #require(try files.identity()).publicKeys
        #expect(keys == ServerDeviceKeys(link: kept.link.hex, relay: kept.relay.hex) && keys.link != keys.relay)
        #expect(try mode(ServerDeviceFiles.keysName) == 0o600)
        #expect(try mode(ServerDeviceFiles.macsName) == 0o600)
        #expect(try mode("lock") == 0o600)
        #expect(try await run("--owner", one) == keys)
        #expect(try await run("--owner", two) == keys)
        #expect(try owners == [one, two])
    }

    @Test func forgottenMacLeavesWithItsDevicesAndNoOther() async throws {
        _ = try await run("--owner", one)
        _ = try await run("--owner", two)
        let keys = try files.identity()?.publicKeys
        #expect(try await run("--forget", one) == nil)
        #expect(try owners == [two])
        #expect(try await run("--forget", one) == nil)
        #expect(try owners == [two] && files.identity()?.publicKeys == keys)
    }

    @Test(arguments: [
        [], ["--owner"], ["--owner", ""], ["--owner", String(repeating: "1A", count: 32)],
        ["--owner", String(repeating: "1a", count: 31)], ["--owner", String(repeating: "1a", count: 33)],
        ["--owner", String(repeating: "zz", count: 32)], ["--owner", " " + String(repeating: "1a", count: 32)],
        ["--trust", String(repeating: "1a", count: 32)],
        ["--owner", String(repeating: "1a", count: 32), "--forget", String(repeating: "1a", count: 32)],
    ])
    func otherArgumentsAreNotTaken(_ arguments: [String]) {
        #expect(ServerDevicesCommand(arguments: arguments) == nil)
    }

    @Test func brokenKeysAreNeverReplaced() async throws {
        _ = try await run("--owner", one)
        let short = Data(#"{"version":1,"keys":"c2hvcnQ="}"#.utf8)
        for bytes in [Data("{".utf8), Data(), short] {
            try bytes.write(to: folder.url.appending(path: ServerDeviceFiles.keysName))
            await #expect(throws: ServerDeviceFiles.Failure.broken(ServerDeviceFiles.keysName)) {
                try await run("--owner", two)
            }
            #expect(try Data(contentsOf: folder.url.appending(path: ServerDeviceFiles.keysName)) == bytes)
        }
        #expect(try owners == [one])
    }

    @Test func brokenListTrustsNobodyUntilAMacComesAgain() async throws {
        let keys = try await run("--owner", one)
        try Data("{".utf8).write(to: folder.url.appending(path: ServerDeviceFiles.macsName))
        #expect(throws: ServerDeviceFiles.Failure.broken(ServerDeviceFiles.macsName)) { try files.macs() }
        #expect(try await run("--owner", two) == keys)
        #expect(try owners == [two])
        #expect(FileManager.default.fileExists(atPath: path("trusted-macs.broken.json")))
    }

    @Test(arguments: [ServerDeviceFiles.keysName, ServerDeviceFiles.macsName])
    func olderFileIsSetAsideByACommandAndNotByAReader(_ name: String) async throws {
        _ = try await run("--owner", one)
        let old = Data(#"{"version":0}"#.utf8)
        try old.write(to: folder.url.appending(path: name))
        #expect(throws: ServerDeviceFiles.Failure.self) {
            if name == ServerDeviceFiles.keysName { _ = try files.identity() } else { _ = try files.macs() }
        }
        #expect(try Data(contentsOf: folder.url.appending(path: name)) == old)
        _ = try await run("--owner", two)
        let kept = name.replacing(".json", with: ".v0.old.json")
        #expect(try Data(contentsOf: folder.url.appending(path: kept)) == old)
        #expect(try owners.contains(two))
    }

    enum Foreign: CaseIterable, Sendable {
        case readByOthers, writtenByOthers, link, folder
    }

    @Test(
        arguments: [ServerDeviceFiles.keysName, ServerDeviceFiles.macsName],
        Foreign.allCases
    )
    func fileOthersCouldReachIsNotRead(_ name: String, _ foreign: Foreign) async throws {
        _ = try await run("--owner", one)
        let (path, moved) = (path(name), path("elsewhere"))
        switch foreign {
        case .readByOthers: try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: path)
        case .writtenByOthers: try FileManager.default.setAttributes([.posixPermissions: 0o602], ofItemAtPath: path)
        case .link:
            try FileManager.default.moveItem(atPath: path, toPath: moved)
            try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: moved)
        case .folder:
            try FileManager.default.removeItem(atPath: path)
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
        }
        #expect(throws: ServerDeviceFiles.Failure.self) {
            if name == ServerDeviceFiles.keysName { _ = try files.identity() } else { _ = try files.macs() }
        }
        await #expect(throws: ServerDeviceFiles.Failure.self) { try await run("--owner", two) }
        if foreign == .link {
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: path) == moved)
        }
    }

    @Test func commandsAtOnceMakeOnePairOfKeysAndLoseNoMac() async throws {
        let owners = (10..<30).map { String(repeating: "\($0)", count: 32) }
        let files = files
        let keys = try await withThrowingTaskGroup(of: ServerDeviceKeys?.self) { group in
            for owner in owners {
                let command = try #require(ServerDevicesCommand(arguments: ["--owner", owner]))
                group.addTask { try await command.run(in: files) }
            }
            return try await group.reduce(into: Set()) { $0.insert($1) }
        }
        #expect(keys.count == 1)
        #expect(try Set(self.owners) == Set(owners))
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.url.path(percentEncoded: false))
        #expect(Set(names) == [ServerDeviceFiles.keysName, ServerDeviceFiles.macsName, "lock"])
    }
}
