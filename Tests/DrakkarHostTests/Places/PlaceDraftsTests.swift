import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// The hidden folders a clone or receipt of a place makes its repository in: written down before they are made, and
/// what a host that stopped mid-making left removed by its next start, nothing else.
@Suite(.hangGuard)
struct PlaceDraftsTests {
    @Test func aMakingsFolderAnEarlierRunLeftGoesAtStartAndNothingElseDoes() async throws {
        let data = try TempFolder()
        let parent = try TempFolder()
        let left = try parent.folder(Self.draftName())
        try parent.write("objects\n", to: left.lastPathComponent + "/.git/packed")
        let unnoted = try parent.folder(Self.draftName())
        let target = try parent.folder("target")
        try parent.write("mine\n", to: "target/notes.txt")
        let link = parent.url.appending(path: Self.draftName())
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let notMakings = try parent.folder("work")
        try Self.writeBook(drafts: [left, link, notMakings], in: data.url)

        let host = InProcessHost(storage: .inFolder(data.url, log: .silent))
        #expect(await eventually { try Self.readBook(in: data.url).drafts.isEmpty })

        #expect(!FileManager.default.fileExists(atPath: Self.path(left)))
        #expect(FileManager.default.fileExists(atPath: Self.path(unnoted)))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: Self.path(link)) == Self.path(target))
        #expect(FileManager.default.fileExists(atPath: Self.path(target.appending(path: "notes.txt"))))
        #expect(FileManager.default.fileExists(atPath: Self.path(notMakings)))
        withExtendedLifetime(host) {}
    }

    @Test func aMakingUnderWayIsSpared() throws {
        let parent = try TempFolder()
        let draft = Self.path(try parent.folder(Self.draftName()))

        #expect(PlaceKeeper.sweep([draft], sparing: [draft], log: .silent) == [draft])
        #expect(FileManager.default.fileExists(atPath: draft))
        #expect(PlaceKeeper.sweep([draft], sparing: [], log: .silent).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: draft))
    }

    @Test func aReceiptWritesItsFolderDownUntilItEnds() async throws {
        let data = try TempFolder()
        let parent = try TempFolder()
        let host = InProcessHost(storage: .inFolder(data.url, log: .silent))
        let client = HostClient(
            identity: HostClient.Identity(
                build: "test-build",
                client: ClientInfo(kind: .mac, id: "place-drafts", name: "Place drafts"),
                requiresExactBuild: true
            )
        )
        try await client.connect(over: await host.connect())
        let target = parent.url.appending(path: "sundial", directoryHint: .isDirectory)
        let bundle = PlaceBundle(size: 4 << 20, sha256: String(repeating: "0", count: 64))
        let streams = try await HostPlaces(client: client)
            .receiveBundle(UUID(), project: ProjectID(), at: target.path, origin: nil, bundle: bundle)
        var answer = PlaceAnswer(streams.inbound)
        let piece = [UInt8](repeating: 7, count: DataChunk.maximumBytes)
        var sent: UInt64 = 0
        while sent < 1 << 20 {
            try await streams.outbound.write(piece, at: sent)
            sent += UInt64(piece.count)
        }
        #expect(try await answer.next() == .received(1 << 20))

        let noted = try Self.readBook(in: data.url).drafts
        #expect(noted.count == 1)
        #expect(noted.allSatisfy { $0.hasPrefix(Self.path(parent.url) + "/" + PlaceKeeper.draftPrefix) })

        try await streams.outbound.write([], at: sent, flags: .end)
        #expect(try await answer.last() == .failed(.offline))
        #expect(try Self.readBook(in: data.url).drafts.isEmpty)
        withExtendedLifetime(host) {}
    }

    @Test func aListOfAnEarlierHostWithoutDraftsReads() throws {
        let sample = Data(#"{"places":[],"removed":[],"version":1}"#.utf8)
        let book = try JSONDecoder().decode(PlaceBookFile.self, from: sample)
        #expect(book == PlaceBookFile())
    }

    private static func draftName() -> String {
        PlaceKeeper.draftPrefix + UUID().uuidString.lowercased()
    }

    private static func path(_ url: URL) -> String {
        let text = url.path(percentEncoded: false)
        return text.count > 1 && text.hasSuffix("/") ? String(text.dropLast()) : text
    }

    private static func writeBook(drafts: [URL], in folder: URL) throws {
        var book = PlaceBookFile()
        book.drafts = drafts.map(path)
        try JSONEncoder().encode(book).write(to: folder.appending(path: PlaceKeeper.fileName))
    }

    private static func readBook(in folder: URL) throws -> PlaceBookFile {
        let file = folder.appending(path: PlaceKeeper.fileName)
        return try JSONDecoder().decode(PlaceBookFile.self, from: Data(contentsOf: file))
    }
}
