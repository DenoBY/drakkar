import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// A video in a place on a server: the host cannot hand it over in pieces, so it is read whole up to the viewers'
/// limit, and once the server answers when it did not.
@MainActor
@Suite(.hangGuard)
struct ServerVideoTests {
    private struct Opened {
        let harness: Harness
        let server: PlaceStoresTests.Server
        let result: InitializeResult
        let place: ProjectStore
        let files: FakeProjectFiles
        let store: FilesStore
    }

    private let movie = Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70])

    private func opened() async throws -> Opened {
        let server = PlaceStoresTests.Server(workspaces: ["ring-buffer"])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        #expect(await eventually { !place.workspaces.isEmpty && place.places.isLive })
        let files = FakeProjectFiles()
        let store = FilesStore(
            project: place,
            services: FilesServices(files: files, languageServers: { _ in NoLanguageServers() })
        )
        return Opened(harness: harness, server: server, result: result, place: place, files: files, store: store)
    }

    @Test func aVideoOnAServerIsReadWholeAndReadAgainWhenRewritten() async throws {
        let opened = try await opened()
        let file = opened.place.main.path.appending(path: "demo.mp4")
        opened.files.putData(file, movie)
        let document = opened.store.open("demo.mp4", in: opened.place.main.path)
        #expect(await eventually { document.content == .viewer(.video) })
        #expect(document.picture?.data == movie)
        #expect(document.fileSize == movie.count)
        #expect(document.videoVersion == 1)
        await opened.store.checkDisk(document)
        #expect(document.videoVersion == 1)
        opened.files.putData(file, movie + movie)
        await opened.store.checkDisk(document)
        #expect(document.picture?.data == movie + movie)
        #expect(document.videoVersion == 2)
        await opened.server.client.disconnect()
    }

    @Test func aVideoOnAServerOver50MBIsTooLargeToShow() async throws {
        let opened = try await opened()
        let file = opened.place.main.path.appending(path: "demo.mp4")
        opened.files.putData(file, movie)
        opened.files.reportedSizes.withLock { $0[file.path(percentEncoded: false)] = 72 << 20 }
        let document = opened.store.open("demo.mp4", in: opened.place.main.path)
        #expect(await eventually { document.content != .loading })
        let reason: String? = if case .unreadable(let reason) = document.content { reason } else { nil }
        #expect(reason?.hasPrefix("demo.mp4 is too large to show") == true)
        #expect(document.fileSize == 72 << 20)
        #expect(opened.files.bytesRead.withLock { $0 } == 0)
        await opened.server.client.disconnect()
    }

    @Test func aVideoThatDidNotOpenWhileTheServerWasAwayOpensOnceItAnswers() async throws {
        let opened = try await opened()
        opened.files.putData(opened.place.main.path.appending(path: "demo.mp4"), movie)
        opened.harness.store.machines.noteUnreached(opened.server.name)
        opened.files.failsSnapshots.withLock { $0 = true }
        let document = opened.store.open("demo.mp4", in: opened.place.main.path)
        #expect(await eventually { document.content != .loading })
        #expect(document.content == .unreadable("Can't open: \(opened.server.name) is offline"))
        opened.files.failsSnapshots.withLock { $0 = false }

        opened.server.answers(opened.harness, opened.result)
        #expect(await eventually { document.content == .viewer(.video) })
        #expect(document.picture?.data == movie)
        await opened.server.client.disconnect()
    }
}
