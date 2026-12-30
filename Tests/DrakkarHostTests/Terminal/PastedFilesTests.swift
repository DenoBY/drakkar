import DrakkarLocalFiles
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

struct PastedFilesTests {
    private let home: TempFolder
    private let pastes: PastedFiles
    private let folder: String

    init() throws {
        home = try TempFolder()
        pastes = .ofMac(home: home.url)
        folder = "\(PathKey.real(home.url))/.drakkar/files"
    }

    private static let day = 24 * 3600

    private func lastUsed(_ days: Int, ago path: String) {
        let time = timeval(tv_sec: Int(Date().timeIntervalSince1970) - days * Self.day, tv_usec: 0)
        #expect(lutimes(path, [time, time]) == 0)
    }

    private func exists(_ path: String) -> Bool {
        var status = stat()
        return lstat(path, &status) == 0
    }

    private func mode(of path: String) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
    }

    private func parent(of path: String) -> String { (path as NSString).deletingLastPathComponent }

    private func isNotRead(_ path: String, _ comment: Comment? = nil) {
        #expect(throws: HostError.notFound, comment ?? "\(path)") { try pastes.read(path) }
    }

    // MARK: - Keeping

    @Test func aFileIsTheUsersAloneAndItsPathPastesAsOneWord() throws {
        let path = try pastes.keep([1, 2], named: "../my photo.jpg")
        #expect(path.hasSuffix("/my_photo.jpg") && !path.contains(" ") && PathKey.real(path).hasPrefix("\(folder)/"))
        #expect(try mode(of: path) == 0o600)
        for holder in [parent(of: path), parent(of: parent(of: path)), folder] {
            #expect(try mode(of: holder) == 0o700)
        }
        #expect(try pastes.keep([1], named: "my photo.jpg") != path)
    }

    @Test func aFolderOpenToOthersIsClosedAndALinkInItsPlaceTakesNothing() throws {
        try FileManager.default.createDirectory(
            atPath: folder,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o755]
        )
        _ = try pastes.keep([1], named: "a")
        #expect(try mode(of: folder) == 0o700)
        let elsewhere = try TempFolder()
        for link in ["\(folder)/first_files", folder] {
            try? FileManager.default.removeItem(atPath: link)
            try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: elsewhere.url.path)
            #expect(throws: (any Error).self) { try pastes.keepFirst([1], named: "a") }
            #expect(try FileManager.default.contentsOfDirectory(atPath: elsewhere.url.path).isEmpty)
        }
    }

    @Test func filesOfBothKindsShareTheRoom() throws {
        let path = try pastes.keep([1], named: "a")
        try FileManager.default.createDirectory(atPath: "\(folder)/first_files", withIntermediateDirectories: true)
        for number in 1..<PastedFiles.mostFiles {
            let own = "\(folder)/\(number.isMultiple(of: 2) ? "first" : "chat")_files/\(UUID().uuidString)"
            #expect(mkdir(own, 0o700) == 0 && FileManager.default.createFile(atPath: "\(own)/a", contents: nil))
        }
        #expect(throws: HostError.refused(.noRoom)) { try pastes.keep([1], named: "a") }
        #expect(throws: HostError.refused(.noRoom)) { try pastes.keepFirst([1], named: "a") }
        lastUsed(31, ago: path)
        _ = try pastes.keepFirst([1], named: "a")
        #expect(!exists(path))
    }

    @Test func theBytesOfAllFilesHaveALimit() throws {
        let large = try pastes.keep([1], named: "a")
        #expect(truncate(large, off_t(PastedFiles.mostBytes - 1)) == 0)
        _ = try pastes.keepFirst([1], named: "a")
        #expect(throws: HostError.refused(.noRoom)) { try pastes.keep([1], named: "a") }
    }

    // MARK: - Removing

    @Test func aFileGoesThirtyDaysAfterItsLastUse() throws {
        let (old, kept) = (try pastes.keep([1], named: "a"), try pastes.keep([1], named: "a"))
        let (oldFirst, read) = (try pastes.keepFirst([1], named: "a"), try pastes.keep([7], named: "a"))
        let firstPath = try #require(pastes.pathOfFirst(oldFirst))
        for path in [old, firstPath, read] { lastUsed(31, ago: path) }
        lastUsed(29, ago: kept)
        #expect(try pastes.read(read) == [7])
        pastes.removeUnused()
        #expect(!exists(parent(of: old)) && pastes.pathOfFirst(oldFirst) == nil && !exists(parent(of: firstPath)))
        #expect(exists(kept) && exists(read))
        isNotRead(old)
    }

    @Test func aFileOfAFirstMessageIsUsedWhenAnAgentBeginsWithIt() throws {
        let id = try pastes.keepFirst([1], named: "a")
        let path = try #require(pastes.pathOfFirst(id))
        lastUsed(31, ago: path)
        #expect(pastes.pathOfFirst(id) == path)
        pastes.removeUnused()
        #expect(exists(path))
    }

    @Test func onlyWhatDrakkarKeptIsRemoved() throws {
        let elsewhere = try TempFolder()
        let foreign = elsewhere.url.appending(path: "\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: foreign, withIntermediateDirectories: true)
        let outside = "\(foreign)/own.txt"
        let path = try pastes.keep([1], named: "a")
        let shelf = parent(of: parent(of: path))
        let link = "\(parent(of: path))/link"
        let linkedFolder = "\(shelf)/\(UUID().uuidString)"
        let inner = "\(shelf)/\(UUID().uuidString)/inner"
        try FileManager.default.createDirectory(atPath: inner, withIntermediateDirectories: true)
        let strangers = ["\(shelf)/notes.txt", "\(folder)/notes.txt", "\(parent(of: folder))/worktrees", "\(inner)/a"]
        for file in strangers + [outside] { try Data([1]).write(to: URL(filePath: file)) }
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: outside)
        try FileManager.default.createSymbolicLink(atPath: linkedFolder, withDestinationPath: foreign)
        let all = strangers + [outside, link, linkedFolder, foreign]
        for file in all + [path, inner, parent(of: inner), parent(of: path)] { lastUsed(90, ago: file) }
        pastes.removeUnused()
        #expect(!exists(path))
        for file in all { #expect(exists(file), "\(file)") }
    }

    @Test func aLinkInPlaceOfTheFolderIsNotFollowed() throws {
        let foreign = PastedFiles(folder: home.url.appending(path: "other/files", directoryHint: .isDirectory))
        let path = try foreign.keep([1], named: "a")
        lastUsed(90, ago: path)
        try FileManager.default.createDirectory(atPath: parent(of: folder), withIntermediateDirectories: true)
        for (link, target) in [
            (folder, parent(of: parent(of: parent(of: path)))), ("\(folder)/chat_files", parent(of: parent(of: path))),
        ] {
            try? FileManager.default.removeItem(atPath: folder)
            try FileManager.default.createDirectory(atPath: parent(of: link), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: target)
            pastes.removeUnused()
            #expect(exists(path))
            isNotRead("\(folder)/chat_files/\((parent(of: path) as NSString).lastPathComponent)/a")
        }
    }

    // MARK: - Reading back

    @Test func aFileIsReadByThePathItsAgentWasGiven() throws {
        let path = try pastes.keep([1, 2], named: "лог.txt")
        #expect(try pastes.read(path) == [1, 2] && pastes.read(PathKey.real(path)) == [1, 2])
        let first = try #require(pastes.pathOfFirst(try pastes.keepFirst([3], named: "a")))
        #expect(try pastes.read(first) == [3])
    }

    @Test func aTextOfAnotherReadsNothingElse() throws {
        let path = PathKey.real(try pastes.keep([1], named: "a.txt"))
        let own = parent(of: path)
        let shelf = parent(of: own)
        let elsewhere = try TempFolder()
        let secret = elsewhere.url.appending(path: "secret").path
        try Data([9]).write(to: URL(filePath: secret))
        let linkedFolder = "\(shelf)/\(UUID().uuidString)"
        try FileManager.default.createSymbolicLink(atPath: "\(own)/link", withDestinationPath: secret)
        try FileManager.default.createSymbolicLink(atPath: linkedFolder, withDestinationPath: elsewhere.url.path)
        try FileManager.default.createDirectory(atPath: "\(own)/inner", withIntermediateDirectories: true)
        try Data([9]).write(to: URL(filePath: "\(own)/inner/a"))
        try Data([9]).write(to: URL(filePath: "\(shelf)/a"))
        #expect(mkfifo("\(own)/pipe", 0o600) == 0)
        let paths = [
            "", "/", "/etc/hosts", secret, "\(own)/link", "\(linkedFolder)/secret", "\(own)/inner", "\(own)/inner/a",
            "\(own)/pipe", own, "\(own)/", shelf, folder, "\(shelf)/a", "\(own)/gone", "\(own)/..", "\(own)/.",
            "\(own)/../../../../secret", "\(own)/./a.txt", "\(shelf)/../chat_files/\(UUID().uuidString)/a",
            "\(folder)/../files/chat_files/\((own as NSString).lastPathComponent)/a.txt", "\(own)//a.txt",
            " \(path)", "\(path) ", "\(path)/", "~/.drakkar/files", "a.txt", "\(folder)/other/\(UUID().uuidString)/a",
        ]
        for path in paths { isNotRead(path) }
        #expect(try pastes.read(path) == [1])
    }

    @Test func aFileOverTheLimitIsNotRead() throws {
        let path = try pastes.keep([1], named: "a")
        #expect(truncate(path, off_t(TerminalPaste.limit + 1)) == 0)
        #expect(throws: HostError.refused(.tooLarge)) { try pastes.read(path) }
    }

    @Test func aFileOfAChatIsNeverReadByAnAgentWithoutAsking() throws {
        let chat = PathKey.real(try pastes.keep([1], named: "a"))
        let first = try #require(pastes.pathOfFirst(try pastes.keepFirst([1], named: "a")))
        #expect(pastes.first.named(in: "\(chat)\n\(first)") == [first])
    }
}
