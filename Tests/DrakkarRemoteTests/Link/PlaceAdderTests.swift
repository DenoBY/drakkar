import DrakkarProtocol
import Foundation
import Testing

@testable import DrakkarMachineLink

/// How Add to reads the repositories of the machines.
@MainActor
struct PlaceAdderTests {
    @Test(arguments: [
        ("git@github.com:DenoBY/drakkar.git", "github.com:DenoBY/drakkar"),
        ("https://github.com/DenoBY/drakkar", "github.com:DenoBY/drakkar"),
        ("https://github.com/DenoBY/drakkar.git/", "github.com:DenoBY/drakkar"),
        ("ssh://git@git.home.lan:2222/team/api.git", "git.home.lan:2222:team/api"),
        ("/srv/git/api.git", "/srv/git/api.git"),
    ])
    func originsReadAsTheSheetsShowThem(origin: String, shown: String) {
        #expect(PlaceAdder.shown(origin: origin) == shown)
    }

    @Test
    func theSendTellsWhatWentOfTheWholeInItsUnitAndTheSpeed() {
        // In the user's locale: its decimal separator may be a comma.
        func line(_ sent: UInt64, _ total: UInt64, _ rate: Int64?) -> String {
            PlaceAdder.sendLine(sent: sent, total: total, perSecond: rate).replacing(",", with: ".")
        }
        #expect(line(129_000_000, 212_000_000, 8_300_000) == "129 of 212 MB · 8.3 MB/s")
        #expect(line(0, 2_400_000_000, nil) == "0 of 2.4 GB")
    }

    @Test
    func aFolderIsTheProjectByARootCommitOrItsOrigin() {
        let mac = PlaceRepository(
            origin: "git@github.com:DenoBY/drakkar.git",
            roots: ["a1"],
            branch: "main",
            head: "f0"
        )
        let shared = PlaceRepository(origin: nil, roots: ["b2", "a1"], branch: "main", head: "f1")
        let sameOrigin = PlaceRepository(
            origin: "https://github.com/DenoBY/drakkar",
            roots: ["c3"],
            branch: nil,
            head: nil
        )
        let other = PlaceRepository(origin: "git@github.com:acme/other.git", roots: ["d4"], branch: "main", head: "f2")
        #expect(PlaceAdder.isSame(shared, as: mac))
        #expect(PlaceAdder.isSame(sameOrigin, as: mac))
        #expect(!PlaceAdder.isSame(other, as: mac))
        #expect(!PlaceAdder.isSame(PlaceRepository(origin: nil, roots: [], branch: nil, head: nil), as: mac))
    }

    @Test
    func theCheckSaysWhatTheFolderSharesAndWhereItIs() {
        let mac = PlaceRepository(
            origin: "git@github.com:DenoBY/drakkar.git",
            roots: ["a1"],
            branch: "main",
            head: "f0"
        )
        let clean = PlaceRepository(
            origin: "git@github.com:DenoBY/drakkar.git",
            roots: ["a1"],
            branch: "main",
            head: "f0"
        )
        #expect(
            PlaceAdder.found(clean, of: "drakkar", sharing: mac)
                == "drakkar: shares the first commit, origin github.com:DenoBY/drakkar · on main, clean"
        )
        let changed = PlaceRepository(
            origin: "https://github.com/DenoBY/drakkar",
            roots: ["z9"],
            branch: "spike",
            head: "f3",
            uncommitted: 2
        )
        #expect(
            PlaceAdder.found(changed, of: "drakkar", sharing: mac)
                == "drakkar: the same origin github.com:DenoBY/drakkar · on spike, 2 uncommitted changes"
        )
    }

    @Test(arguments: [
        ("~/projects/drakkar", "~/projects/"),
        ("~/projects/drakkar/", "~/projects/"),
        ("~/drakkar", "~/"),
        ("/srv/git/api", "/srv/git/"),
        ("drakkar", "~/"),
        ("", "~/"),
    ])
    func chooseStartsInTheFolderAboveThePathTyped(typed: String, start: String) {
        #expect(PlaceSheets.folder(holding: typed) == start)
    }

    @Test
    func thePickerReadsTheServersPathsWithItsHome() {
        let home = URL(filePath: "/home/dev", directoryHint: .isDirectory)
        #expect(RemoteFolders.resolved("~/projects/", home: home).path(percentEncoded: false) == "/home/dev/projects/")
        #expect(RemoteFolders.resolved("~", home: home) == home)
        #expect(RemoteFolders.resolved("~/", home: home) == home)
        #expect(RemoteFolders.resolved("/srv/", home: home).path(percentEncoded: false) == "/srv/")
        #expect(RemoteFolders.resolved("", home: home).path(percentEncoded: false) == "/")
        #expect(RemoteFolders.resolved(" ~/a ", home: home).path(percentEncoded: false) == "/home/dev/a/")
        #expect(RemoteFolders.resolved("~", home: URL(filePath: "/")).path(percentEncoded: false) == "/")
    }

    @Test
    func useAFolderTellsAFolderMissingWithoutGitOfAnotherProjectOrUnanswered() {
        let mac = PlaceRepository(origin: "git@github.com:acme/primrose.git", roots: ["a1"], branch: "main", head: "f0")
        let folder = "~/projects/Primrose"
        let path = URL(filePath: "/home/dev/projects/Primrose", directoryHint: .isDirectory)
        func check(_ facts: Result<PlaceFacts, HostError>) -> PlaceAdder.FolderCheck {
            PlaceAdder.checked(facts, folder: folder, project: "Primrose", source: mac)
        }
        // No answer is no verdict: the check waits for the server.
        #expect(check(.failure(.offline)) == .unanswered)
        #expect(check(.failure(.outcomeUnknown)) == .unanswered)
        #expect(check(.success(PlaceFacts(path: path, exists: false))) == .problem(.missingFolder(folder)))
        #expect(check(.success(PlaceFacts(path: path, exists: true))) == .problem(.notARepository(folder)))
        let other = PlaceRepository(origin: nil, roots: ["d4"], branch: "main", head: "f2")
        #expect(
            check(.success(PlaceFacts(path: path, exists: true, repository: other)))
                == .problem(.notThisRepository(folder: folder, origin: nil))
        )
        #expect(check(.failure(.place(.invalidPath))) == .problem(.invalidPath(folder)))
        let same = PlaceRepository(origin: nil, roots: ["a1"], branch: "main", head: "f0")
        #expect(
            check(.success(PlaceFacts(path: path, exists: true, repository: same)))
                == .found("Primrose: shares the first commit · on main, clean")
        )
    }
}
