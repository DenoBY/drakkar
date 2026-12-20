import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// Send to <machine> of the Files tree: a project's scripts go from this Mac to its place on a server, files that
/// differ there only once the user agrees, and each send ends in a notice.
@MainActor
@Suite(.hangGuard)
struct FileSendTests {
    /// This Mac's checkout and the server's place of one project, real folders; the Mac's with the scripts of
    /// `.drakkar/workspace/`, `setup.sh` executable.
    private struct Folders {
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: "drakkar-send-\(UUID().uuidString)", directoryHint: .isDirectory)
        var mac: URL { base.appending(path: "mac/sundial", directoryHint: .isDirectory) }
        var server: URL { base.appending(path: "server/sundial", directoryHint: .isDirectory) }

        init() throws {
            try FileManager.default.createDirectory(at: server, withIntermediateDirectories: true)
            try write("echo setup\n", to: "setup.sh", in: mac)
            try write("echo teardown\n", to: "teardown.sh", in: mac)
            try write("{}\n", to: "workspace.json", in: mac)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: mac.appending(path: ".drakkar/workspace/setup.sh").path(percentEncoded: false)
            )
        }

        func write(_ text: String, to name: String, in root: URL) throws {
            let file = root.appending(path: ".drakkar/workspace/\(name)")
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data(text.utf8).write(to: file)
        }

        func read(_ name: String, in root: URL) throws -> String {
            try String(contentsOf: root.appending(path: ".drakkar/workspace/\(name)"), encoding: .utf8)
        }

        func isExecutable(_ name: String, in root: URL) -> Bool {
            FileManager.default.isExecutableFile(
                atPath: root.appending(path: ".drakkar/workspace/\(name)").path(percentEncoded: false)
            )
        }

        func remove() {
            try? FileManager.default.removeItem(at: base)
        }
    }

    /// The project on this Mac with its place on the server answering, and the Files of each.
    private struct Setup {
        let server: PlaceStoresTests.Server
        let harness: Harness
        let project: ProjectStore
        let place: ProjectStore
        let hostId: HostID
        let macFiles: FilesStore
        let placeFiles: FilesStore
    }

    private func setUp(_ folders: Folders) async throws -> Setup {
        let server = PlaceStoresTests.Server(workspaces: [], root: folders.server)
        let harness = Harness(root: folders.mac, servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        let services = FilesServices(files: FakeProjectFiles(), languageServers: { _ in NoLanguageServers() })
        return Setup(
            server: server,
            harness: harness,
            project: project,
            place: place,
            hostId: result.hostId,
            macFiles: FilesStore(project: project, services: services),
            placeFiles: FilesStore(project: place, services: services)
        )
    }

    private func sent(_ title: String, _ text: String, show: FileSendShow? = nil) -> ProjectNotice {
        .filesSent(FilesSentNotice(tone: .done, title: title, text: text, show: show))
    }

    @Test func eachPlaceListsTheProjectsOtherMachinesAndOneThatDoesNotAnswerGreyed() async throws {
        let folders = try Folders()
        defer { folders.remove() }
        let alone = Harness(root: folders.mac)
        let lone = await alone.open()
        let services = FilesServices(files: FakeProjectFiles(), languageServers: { _ in NoLanguageServers() })
        // A project on one machine has nowhere to send to.
        #expect(FilesStore(project: lone, services: services).sendTargets.isEmpty)

        let setup = try await setUp(folders)
        #expect(
            setup.macFiles.sendTargets == [
                FileSendTarget(hostId: setup.hostId, name: "dev-1", isThisMac: false, isReachable: true)
            ]
        )
        let thisMac = setup.harness.store.services.thisMacId
        #expect(
            setup.placeFiles.sendTargets == [
                FileSendTarget(hostId: thisMac, name: "This Mac", isThisMac: true, isReachable: true)
            ]
        )
        setup.harness.store.machines.noteUnreached(setup.server.name)
        #expect(setup.macFiles.sendTargets.map(\.isReachable) == [false])
        await setup.server.client.disconnect()
    }

    @Test func aFolderTheServerLacksGoesAtOnceWithItsExecutableBit() async throws {
        let folders = try Folders()
        defer { folders.remove() }
        let setup = try await setUp(folders)
        let target = try #require(setup.macFiles.sendTargets.first)

        await setup.macFiles.send(".drakkar/workspace", isFolder: true, to: target)
        #expect(setup.macFiles.sendRequest == nil)
        let item = FileSendItem(path: ".drakkar/workspace", isFolder: true)
        #expect(
            setup.project.notice
                == sent(
                    "Sent .drakkar/workspace/ to dev-1",
                    "3 files",
                    show: FileSendShow(hostId: setup.hostId, machine: "dev-1", item: item)
                )
        )
        #expect(try folders.read("setup.sh", in: folders.server) == "echo setup\n")
        // The send showed in the corner while it went, and ended with it.
        #expect(setup.harness.store.activities.activities.isEmpty)
        #expect(folders.isExecutable("setup.sh", in: folders.server))
        #expect(!folders.isExecutable("workspace.json", in: folders.server))

        // Nothing differs any more.
        await setup.macFiles.send(".drakkar/workspace", isFolder: true, to: target)
        #expect(setup.project.notice == sent("Already the same on dev-1", ".drakkar/workspace/ · 3 files"))
        await setup.server.client.disconnect()
    }

    @Test func filesThatDifferThereWaitForReplaceAndCancelLeavesThem() async throws {
        let folders = try Folders()
        defer { folders.remove() }
        let setup = try await setUp(folders)
        try folders.write("echo old\n", to: "setup.sh", in: folders.server)
        try folders.write("{}\n", to: "workspace.json", in: folders.server)
        let target = try #require(setup.macFiles.sendTargets.first)

        await setup.macFiles.send(".drakkar/workspace", isFolder: true, to: target)
        let request = try #require(setup.macFiles.sendRequest)
        #expect(request.plan.replaced.map(\.file.path) == [".drakkar/workspace/setup.sh"])
        #expect(request.plan.added.map(\.path) == [".drakkar/workspace/teardown.sh"])
        #expect(FileSendWords.question(request) == "Replace 1 file on dev-1?")
        let lead = FileSendWords.lead(request)
        #expect(lead.text == "This file in .drakkar/workspace/ on dev-1 differs from this Mac's:")
        #expect(lead.path == ".drakkar/workspace/")
        #expect(request.item.shown(request.plan.replaced[0].file.path) == "setup.sh")
        #expect(FileSendWords.rest(request) == "1 new file is added. Files that are the same stay as they are.")

        await setup.macFiles.answerSend(request, false)
        #expect(setup.macFiles.sendRequest == nil)
        #expect(try folders.read("setup.sh", in: folders.server) == "echo old\n")
        #expect(
            !FileManager.default.fileExists(
                atPath: folders.server.appending(path: ".drakkar/workspace/teardown.sh").path(percentEncoded: false)
            )
        )

        await setup.macFiles.send(".drakkar/workspace", isFolder: true, to: target)
        await setup.macFiles.answerSend(try #require(setup.macFiles.sendRequest), true)
        #expect(try folders.read("setup.sh", in: folders.server) == "echo setup\n")
        #expect(try folders.read("teardown.sh", in: folders.server) == "echo teardown\n")
        let item = FileSendItem(path: ".drakkar/workspace", isFolder: true)
        #expect(
            setup.project.notice
                == sent(
                    "Sent .drakkar/workspace/ to dev-1",
                    "1 replaced, 1 added",
                    show: FileSendShow(hostId: setup.hostId, machine: "dev-1", item: item)
                )
        )
        await setup.server.client.disconnect()
    }

    @Test func aSecondSendThatDiffersWaitsForTheFirstAnswerAndEachActsOnItsOwnFiles() async throws {
        let folders = try Folders()
        defer { folders.remove() }
        let setup = try await setUp(folders)
        try folders.write("echo old\n", to: "setup.sh", in: folders.server)
        try folders.write("{\"old\": true}\n", to: "workspace.json", in: folders.server)
        let target = try #require(setup.macFiles.sendTargets.first)

        await setup.macFiles.send(".drakkar/workspace/setup.sh", isFolder: false, to: target)
        let first = try #require(setup.macFiles.sendRequest)
        await setup.macFiles.send(".drakkar/workspace/workspace.json", isFolder: false, to: target)
        // The question on screen stays the first one; the same send again is not asked twice.
        await setup.macFiles.send(".drakkar/workspace/setup.sh", isFolder: false, to: target)
        #expect(setup.macFiles.sendRequest == first)
        #expect(setup.macFiles.sender.queue.map(\.item.path) == [".drakkar/workspace/workspace.json"])

        await setup.macFiles.answerSend(first, true)
        #expect(try folders.read("setup.sh", in: folders.server) == "echo setup\n")
        #expect(try folders.read("workspace.json", in: folders.server) == "{\"old\": true}\n")
        let second = try #require(setup.macFiles.sendRequest)
        #expect(second.item.path == ".drakkar/workspace/workspace.json")

        // An answer to the question already answered leaves the one on screen alone.
        await setup.macFiles.answerSend(first, true)
        #expect(setup.macFiles.sendRequest == second)
        #expect(try folders.read("workspace.json", in: folders.server) == "{\"old\": true}\n")

        await setup.macFiles.answerSend(second, true)
        #expect(setup.macFiles.sendRequest == nil)
        #expect(try folders.read("workspace.json", in: folders.server) == "{}\n")
        #expect(try folders.read("setup.sh", in: folders.server) == "echo setup\n")
        await setup.server.client.disconnect()
    }

    @Test func aFileGoesBackToThisMacFromTheServersTree() async throws {
        let folders = try Folders()
        defer { folders.remove() }
        let setup = try await setUp(folders)
        try folders.write("echo from the server\n", to: "setup.sh", in: folders.server)
        let target = try #require(setup.placeFiles.sendTargets.first)

        await setup.placeFiles.send(".drakkar/workspace/setup.sh", isFolder: false, to: target)
        let request = try #require(setup.placeFiles.sendRequest)
        #expect(
            FileSendWords.lead(request) == FileSendWords.Lead(before: "This file on This Mac differs from dev-1's:")
        )
        #expect(request.item.shown(request.plan.replaced[0].file.path) == ".drakkar/workspace/setup.sh")
        #expect(FileSendWords.rest(request).isEmpty)
        await setup.placeFiles.answerSend(request, true)
        #expect(try folders.read("setup.sh", in: folders.mac) == "echo from the server\n")
        // The file was not executable on the server: it no longer is here.
        #expect(!folders.isExecutable("setup.sh", in: folders.mac))
        #expect(setup.place.notice?.isSent == true)
        await setup.server.client.disconnect()
    }

    @Test func replaceAfterThePlaceThereWentFailsAndWritesNothing() async throws {
        let folders = try Folders()
        defer { folders.remove() }
        let setup = try await setUp(folders)
        try folders.write("echo old\n", to: "setup.sh", in: folders.server)
        let target = try #require(setup.macFiles.sendTargets.first)

        await setup.macFiles.send(".drakkar/workspace/setup.sh", isFolder: false, to: target)
        let request = try #require(setup.macFiles.sendRequest)
        setup.harness.store.knownProjects.removePlace(on: setup.hostId, fromProjectAt: setup.project.project.root)
        #expect(setup.project.placeStore(on: setup.hostId) == nil)

        await setup.macFiles.answerSend(request, true)
        #expect(try folders.read("setup.sh", in: folders.server) == "echo old\n")
        #expect(
            setup.project.notice
                == .filesSent(
                    FilesSentNotice(
                        tone: .error,
                        title: "Couldn’t send .drakkar/workspace/setup.sh to dev-1",
                        text: "dev-1 has no place of the project"
                    )
                )
        )
        await setup.server.client.disconnect()
    }

    @Test func pathsSentTogetherKeepTheLimitsOfOne() {
        let file = { (index: Int, size: Int) in
            SentFile(path: "f\(index)", size: size, sha256: "", isExecutable: false)
        }
        #expect(!FileSender.outgrowsLimits(FileSendPlan(added: [file(0, 10)], same: [file(1, 10)])))
        let many = (0...FileSendPath.fileLimit).map { file($0, 1) }
        #expect(FileSender.outgrowsLimits(FileSendPlan(added: many)))
        let half = FileSendPath.byteLimit / 2 + 1
        #expect(FileSender.outgrowsLimits(FileSendPlan(added: [file(0, half)], same: [file(1, half)])))
        #expect(
            FileSender.reason(FileSendFailure.source(HostError.refused(.tooLarge)), from: "This Mac", to: "dev-1")
                == "more than \(FileSendPath.fileLimit.formatted()) files or 256 MB to send"
        )
    }

    @Test func aServerThatStopsAnsweringFailsTheSendWithItsName() async throws {
        let folders = try Folders()
        defer { folders.remove() }
        let setup = try await setUp(folders)
        let target = try #require(setup.macFiles.sendTargets.first)
        await setup.server.client.disconnect()

        await setup.macFiles.send(".drakkar/workspace", isFolder: true, to: target)
        #expect(
            setup.project.notice
                == .filesSent(
                    FilesSentNotice(
                        tone: .error,
                        title: "Couldn’t send .drakkar/workspace/ to dev-1",
                        text: "dev-1 stopped answering"
                    )
                )
        )
        #expect(setup.macFiles.sendRequest == nil)
        #expect(setup.harness.store.activities.activities.isEmpty)
    }
}

extension ProjectNotice {
    /// True for the notice of a send that went.
    fileprivate var isSent: Bool {
        if case .filesSent(let notice) = self { notice.tone == .done && notice.show != nil } else { false }
    }
}
