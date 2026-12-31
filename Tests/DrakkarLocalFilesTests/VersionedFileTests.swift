import DrakkarLocalFiles
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

struct VersionedFileTests {
    private struct Journal: Codable, Sendable, Equatable {
        var head: Int
        var path: String
        var at: Date
    }

    /// The same file as its writers made it before ``VersionedFile``: the version a member of the content.
    private struct JournalWithVersion: Codable {
        var version: Int
        var head: Int
        var path: String
        var at: Date
    }

    private enum One: Int, DataFileVersions {
        case v1 = 1
        static let kind = DataFileKind.userData
        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }

    /// Version 1 gives no step though version 2 follows: a fault of the versions.
    private enum StopsEarly: Int, DataFileVersions {
        case v1 = 1
        case v2 = 2
        static let kind = DataFileKind.userData
        func upgraded(_ file: JSONValue) -> JSONValue? {
            nil
        }
    }

    private enum Two: Int, DataFileVersions {
        case v2 = 2
        static let kind = DataFileKind.userData
        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v2: nil
            }
        }
    }

    private enum Three: Int, DataFileVersions {
        case v3 = 3
        static let kind = DataFileKind.userData
        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v3: nil
            }
        }
    }

    private enum Five: Int, DataFileVersions {
        case v5 = 5
        static let kind = DataFileKind.userData
        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v5: nil
            }
        }
    }

    private enum Nine: Int, DataFileVersions {
        case v9 = 9
        static let kind = DataFileKind.userData
        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v9: nil
            }
        }
    }

    /// Version 3 named the head `top`; version 4 is today's.
    private enum TopToHead: Int, DataFileVersions {
        case v3 = 3
        case v4

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v3:
                guard case .object(var object) = file else { return file }
                object["head"] = object.removeValue(forKey: "top")
                return .object(object)
            case .v4:
                return nil
            }
        }
    }

    private enum FromFour: Int, DataFileVersions {
        case v4 = 4
        static let kind = DataFileKind.userData
        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v4: nil
            }
        }
    }

    private enum CacheFromFour: Int, DataFileVersions {
        case v4 = 4
        static let kind = DataFileKind.cache
        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v4: nil
            }
        }
    }

    private enum CacheTwo: Int, DataFileVersions {
        case v2 = 2
        static let kind = DataFileKind.cache
        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v2: nil
            }
        }
    }

    /// Version 1 stated no version; version 2 is today's.
    private enum ImpliedTwo: Int, DataFileVersions {
        case v1 = 1
        case v2

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: file
            case .v2: nil
            }
        }
    }

    private static let journal = Journal(head: 7, path: "/Users/dev/a.json", at: Date(timeIntervalSince1970: 1_000))

    private static func file<Versions: DataFileVersions>(
        in temp: TempFolder,
        _ versions: Versions.Type = Two.self
    ) -> VersionedFile<Journal> {
        VersionedFile(url: temp.url.appending(path: "journal.json"), versions: versions, mode: 0o600)
    }

    private static func names(in temp: TempFolder) throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: temp.url.path(percentEncoded: false)))
    }

    private static func mode(of file: URL) -> mode_t? {
        var info = stat()
        guard lstat(file.path(percentEncoded: false), &info) == 0 else { return nil }
        return info.st_mode & 0o7777
    }

    @Test("No file reads as missing")
    func missing() throws {
        let temp = try TempFolder()
        guard case .missing = Self.file(in: temp).read() else { Issue.record("read a file that is not there"); return }
    }

    @Test("A file with a version field reads back with its version, written 0600 with the version key")
    func fieldVersion() throws {
        let temp = try TempFolder()
        let file = Self.file(in: temp)
        try file.write(Self.journal)

        guard case .content(let content, let version) = file.read() else { Issue.record("not read"); return }
        #expect(content == Self.journal)
        #expect(version == 2)
        #expect(try String(contentsOf: file.url, encoding: .utf8).contains(#""version" : 2"#))
        #expect(Self.mode(of: file.url) == 0o600)
    }

    @Test("A file without the version field it should have is broken")
    func fieldMissing() throws {
        let temp = try TempFolder()
        _ = try temp.write(#"{"head": 7, "path": "/a", "at": "2001-01-01T00:00:00Z"}"#, to: "journal.json")
        guard case .broken = Self.file(in: temp).read() else { Issue.record("read without a version"); return }
    }

    @Test("An implied version reads a file without the key as version 1 and writes none, whatever the root")
    func impliedVersion() throws {
        let temp = try TempFolder()
        let names = VersionedFile<[String: String]>(
            url: temp.url.appending(path: "names.json"),
            versions: One.self,
            stamp: .implied,
            coding: .compact
        )
        try names.write(["a/b": "c"])
        #expect(try Data(contentsOf: names.url) == Data(#"{"a\/b":"c"}"#.utf8))
        guard case .content(let read, let version) = names.read() else { Issue.record("not read"); return }
        #expect(read == ["a/b": "c"])
        #expect(version == 1)

        let list = VersionedFile<[String]>(
            url: temp.url.appending(path: "list.json"),
            versions: One.self,
            stamp: .implied
        )
        try list.write(["x"])
        #expect(list.read().content == ["x"])
    }

    @Test("An implied file goes to version 2 with the key, keeping the file of version 1 beside it")
    func impliedUpgraded() throws {
        let temp = try TempFolder()
        let original = #"{"head": 7, "path": "/a", "at": "2001-01-01T00:00:00Z"}"#
        _ = try temp.write(original, to: "journal.json")
        let file = VersionedFile<Journal>(
            url: temp.url.appending(path: "journal.json"),
            versions: ImpliedTwo.self,
            stamp: .implied
        )
        guard case .content(let read, 1) = file.read() else { Issue.record("not read"); return }

        try file.write(read)
        #expect(try String(contentsOf: temp.url.appending(path: "journal.v1.json"), encoding: .utf8) == original)
        #expect(try String(contentsOf: file.url, encoding: .utf8).contains(#""version" : 2"#))
        guard case .content(read, 2) = file.read() else { Issue.record("not version 2"); return }
    }

    @Test("A write over a user file stating version 0 keeps a copy of it and does not trap")
    func writeOverVersionZero() throws {
        let temp = try TempFolder()
        _ = try temp.write(#"{"version": 0}"#, to: "journal.json")
        let file = Self.file(in: temp)
        try file.write(Self.journal)
        #expect(
            try String(contentsOf: temp.url.appending(path: "journal.v0.json"), encoding: .utf8) == #"{"version": 0}"#
        )
        guard case .content(_, 2) = file.read() else { Issue.record("not written"); return }
    }

    @Test("An implied version still sees a newer file's version field, and a key of another type is content")
    func impliedSeesNewer() throws {
        let temp = try TempFolder()
        let file = VersionedFile<[String: String]>(
            url: temp.url.appending(path: "names.json"),
            versions: One.self,
            stamp: .implied
        )
        _ = try temp.write(#"{"version": 2, "a": "b"}"#, to: "names.json")
        guard case .newer(2) = file.read() else { Issue.record("read a newer file"); return }

        _ = try temp.write(#"{"version": "spring"}"#, to: "names.json")
        #expect(file.read().content == ["version": "spring"])
    }

    @Test("A newer file is not read and not written over")
    func newerRefused() throws {
        let temp = try TempFolder()
        let newer = Self.file(in: temp, Three.self)
        try newer.write(Self.journal)
        let before = try Data(contentsOf: newer.url)

        let file = Self.file(in: temp)
        guard case .newer(3) = file.read() else { Issue.record("read a newer file"); return }
        #expect(file.read().keepsFile)
        #expect(throws: VersionedFileError.newer(version: 3)) { try file.write(Self.journal) }
        #expect(try Data(contentsOf: file.url) == before)
        #expect(try Self.names(in: temp) == ["journal.json"])
    }

    @Test("An older file goes up the steps to today's version; its first write keeps the original beside it")
    func upgradedThenCopied() throws {
        let temp = try TempFolder()
        let original = #"{"version": 3, "top": 7, "path": "/Users/dev/a.json", "at": "2001-01-01T00:16:40Z"}"#
        _ = try temp.write(original, to: "journal.json")
        _ = try temp.write("an earlier copy", to: "journal.v2.json")
        let file = Self.file(in: temp, TopToHead.self)
        let at = Date(timeIntervalSinceReferenceDate: 1000)

        guard case .content(let read, 3) = file.read() else { Issue.record("not upgraded"); return }
        #expect(read == Journal(head: 7, path: "/Users/dev/a.json", at: at))
        #expect(try Self.names(in: temp) == ["journal.json", "journal.v2.json"])

        try file.write(read)
        #expect(try String(contentsOf: temp.url.appending(path: "journal.v3.json"), encoding: .utf8) == original)
        #expect(try Self.names(in: temp) == ["journal.json", "journal.v3.json"])
        guard case .content(read, 4) = file.read() else { Issue.record("upgraded again"); return }

        try file.write(read)
        #expect(try String(contentsOf: temp.url.appending(path: "journal.v3.json"), encoding: .utf8) == original)
    }

    @Test("An older file whose versions give no step to today's is broken, in words for people")
    func upgradeStopped() throws {
        let temp = try TempFolder()
        _ = try temp.write(
            #"{"version": 1, "head": 7, "path": "/Users/dev/a.json", "at": "2001-01-01T00:16:40Z"}"#,
            to: "journal.json"
        )
        guard case .broken(let error) = Self.file(in: temp, StopsEarly.self).read() else {
            Issue.record("expected the file broken")
            return
        }
        #expect(ErrorText.of(error) == "This Drakkar's upgrade of the file stopped at version 1.")
        #expect(
            ErrorText.of(DataFileUpgradeError.noVersion(3)) == "This Drakkar does not know version 3 of the file."
        )
        #expect(
            ErrorText.of(DataFileUpgradeError.stepPastLast(4))
                == "This Drakkar's upgrade of the file went past version 4, the last it knows."
        )
    }

    @Test("The user's file older than the oldest version read is moved aside, not over another")
    func olderUserFileSetAside() throws {
        let temp = try TempFolder()
        let file = Self.file(in: temp, FromFour.self)
        _ = try temp.write("an earlier one", to: "journal.v3.old.json")
        let original = #"{"version": 3, "head": 7, "path": "/a", "at": "2001-01-01T00:00:00Z"}"#
        _ = try temp.write(original, to: "journal.json")

        guard case .missing = file.read() else { Issue.record("read an older file"); return }
        let aside = temp.url.appending(path: "journal.v3.old-2.json")
        #expect(try String(contentsOf: aside, encoding: .utf8) == original)
        let earlier = temp.url.appending(path: "journal.v3.old.json")
        #expect(try String(contentsOf: earlier, encoding: .utf8) == "an earlier one")

        try file.write(Self.journal)
        guard case .content(_, 4) = file.read() else { Issue.record("not written anew"); return }
    }

    @Test("A cache older than the oldest version read reads as missing and is written over")
    func olderCacheRebuilt() throws {
        let temp = try TempFolder()
        _ = try temp.write(
            #"{"version": 3, "head": 7, "path": "/a", "at": "2001-01-01T00:00:00Z"}"#,
            to: "journal.json"
        )
        let cache = Self.file(in: temp, CacheFromFour.self)
        guard case .missing = cache.read() else { Issue.record("read an older cache"); return }
        #expect(try Self.names(in: temp) == ["journal.json"])
        try cache.write(Self.journal)
        guard case .content(_, 4) = cache.read() else { Issue.record("not rebuilt"); return }
        #expect(try Self.names(in: temp) == ["journal.json"])
    }

    @Test("The write checks the disk again: a newer file another process wrote since the read stays")
    func newerSinceRead() throws {
        let temp = try TempFolder()
        let file = Self.file(in: temp)
        try file.write(Self.journal)
        guard case .content = file.read() else { Issue.record("not read"); return }

        try Self.file(in: temp, Five.self).write(Self.journal)
        #expect(throws: VersionedFileError.newer(version: 5)) { try file.write(Self.journal) }
    }

    @Test("A cache replaces a newer build's file")
    func cacheReplacesNewer() throws {
        let temp = try TempFolder()
        try Self.file(in: temp, Nine.self).write(Self.journal)
        let cache = VersionedFile<Journal>(
            url: temp.url.appending(path: "journal.json"),
            versions: CacheTwo.self,
            replacesNewer: true
        )
        guard case .newer(9) = cache.read() else { Issue.record("read a newer file"); return }
        try cache.write(Self.journal)
        guard case .content(_, 2) = cache.read() else { Issue.record("not replaced"); return }
    }

    @Test("A broken file is set aside beside it, replacing an older broken one; then the file writes anew")
    func brokenSetAside() throws {
        let temp = try TempFolder()
        let file = Self.file(in: temp)
        _ = try temp.write("older", to: "journal.broken.json")
        _ = try temp.write(#"{"version": 2, "head": "seven"}"#, to: "journal.json")

        guard case .broken = file.read() else { Issue.record("read a broken file"); return }
        #expect(!file.read().keepsFile)
        let aside = try #require(file.setAside())
        #expect(aside.lastPathComponent == "journal.broken.json")
        #expect(try String(contentsOf: aside, encoding: .utf8) == #"{"version": 2, "head": "seven"}"#)
        guard case .missing = file.read() else { Issue.record("still there"); return }

        _ = try temp.write("not json", to: "journal.json")
        guard case .broken = file.read() else { Issue.record("read text"); return }
        #expect(BrokenFile.setAside(temp.url.appending(path: "gone.json")) == nil)
    }

    @Test("In a folder of one file per element, the copy, the older and the broken file are hidden")
    func hiddenInElementFolder() throws {
        let temp = try TempFolder()
        let url = temp.url.appending(path: "api.json")
        let upgraded = VersionedFile<Journal>(url: url, versions: TopToHead.self, inElementFolder: true)
        _ = try temp.write(#"{"version": 3, "top": 7, "path": "/a", "at": "2001-01-01T00:00:00Z"}"#, to: "api.json")
        let read = try #require(upgraded.read().content)
        try upgraded.write(read)
        #expect(upgraded.sibling(marked: "v3").lastPathComponent == ".api.v3.json")
        #expect(try Self.names(in: temp) == ["api.json", ".api.v3.json"])

        let older = VersionedFile<Journal>(url: url, versions: Five.self, inElementFolder: true)
        guard case .missing = older.read() else { Issue.record("read an older file"); return }
        #expect(try Self.names(in: temp) == [".api.v4.old.json", ".api.v3.json"])

        _ = try temp.write("not json", to: "api.json")
        #expect(older.setAside()?.lastPathComponent == ".api.broken.json")
        #expect(try Self.names(in: temp) == [".api.v4.old.json", ".api.v3.json", ".api.broken.json"])
    }

    private static func write(_ text: String, to name: String, daysAgo days: Double, in temp: TempFolder) throws {
        let file = try temp.write(text, to: name)
        try FileManager.default.setAttributes(
            [.modificationDate: Date.now.addingTimeInterval(-days * 24 * 60 * 60)],
            ofItemAtPath: file.path(percentEncoded: false)
        )
    }

    private static let current = #"{"version": 4, "head": 7, "path": "/a", "at": "2001-01-01T00:00:00Z"}"#

    @Test("A copy kept before a write goes 30 days after it was put there", arguments: [false, true])
    func expiredCopy(hidden: Bool) throws {
        let temp = try TempFolder()
        let dot = hidden ? "." : ""
        let file = VersionedFile<Journal>(
            url: temp.url.appending(path: "journal.json"),
            versions: TopToHead.self,
            inElementFolder: hidden
        )
        let others = ["v3.old", "v2.old-2", "broken", "v4", "v5"].map { "\(dot)journal.\($0).json" }
        try Self.write(Self.current, to: "journal.json", daysAgo: 400, in: temp)
        for name in others { try Self.write("kept", to: name, daysAgo: 400, in: temp) }

        try Self.write("a copy", to: "\(dot)journal.v3.json", daysAgo: 29, in: temp)
        #expect(file.read().content != nil)
        #expect(try Self.names(in: temp) == Set(others + ["journal.json", "\(dot)journal.v3.json"]))

        try Self.write("a copy", to: "\(dot)journal.v3.json", daysAgo: 31, in: temp)
        #expect(file.read().content != nil)
        #expect(try Self.names(in: temp) == Set(others + ["journal.json"]))
    }

    @Test("An old copy stays while its file is gone, broken, newer or still of the copy's version")
    func expiredCopyWithoutItsFile() throws {
        let temp = try TempFolder()
        let file = Self.file(in: temp, TopToHead.self)
        try Self.write("a copy", to: "journal.v3.json", daysAgo: 31, in: temp)

        guard case .missing = file.read() else { Issue.record("read a missing file"); return }
        for text in [
            "{", #"{"version": 4, "head": "no number"}"#, #"{"version": 5}"#,
            #"{"version": 3, "top": 7, "path": "/a", "at": "2001-01-01T00:00:00Z"}"#,
        ] {
            _ = try temp.write(text, to: "journal.json")
            _ = file.read()
            #expect(try Self.names(in: temp) == ["journal.json", "journal.v3.json"], "\(text)")
        }
    }

    @Test("An old copy that is a link, or in a folder that is one, stays")
    func expiredCopyBehindLink() throws {
        let temp = try TempFolder()
        let files = FileManager.default
        try Self.write("elsewhere", to: "elsewhere.json", daysAgo: 31, in: temp)
        _ = try temp.write(Self.current, to: "journal.json")
        let link = temp.url.appending(path: "journal.v3.json")
        try files.createSymbolicLink(at: link, withDestinationURL: temp.url.appending(path: "elsewhere.json"))
        #expect(Self.file(in: temp, TopToHead.self).read().content != nil)
        #expect(try Self.names(in: temp) == ["elsewhere.json", "journal.json", "journal.v3.json"])

        let outside = try TempFolder()
        _ = try outside.write(Self.current, to: "journal.json")
        try Self.write("a copy", to: "journal.v3.json", daysAgo: 31, in: outside)
        let folder = temp.url.appending(path: "linked", directoryHint: .notDirectory)
        try files.createSymbolicLink(at: folder, withDestinationURL: outside.url)
        let file = VersionedFile<Journal>(url: folder.appending(path: "journal.json"), versions: TopToHead.self)
        #expect(file.read().content != nil)
        #expect(try Self.names(in: outside) == ["journal.json", "journal.v3.json"])
    }

    @Test("A replacement sets a broken file aside first, and leaves a newer or unreadable one as it is")
    func replace() throws {
        let temp = try TempFolder()
        let file = Self.file(in: temp)
        _ = try temp.write("not json", to: "journal.json")
        try file.replace(with: Self.journal)
        #expect(file.read().content == Self.journal)
        #expect(try String(contentsOf: file.sibling(marked: "broken"), encoding: .utf8) == "not json")

        try Self.file(in: temp, Three.self).write(Self.journal)
        let newer = try Data(contentsOf: file.url)
        #expect(throws: VersionedFileError.newer(version: 3)) { try file.replace(with: Self.journal) }
        #expect(try Data(contentsOf: file.url) == newer)

        let unreadable = try TempFolder()
        let folder = try unreadable.folder("journal.json")
        #expect(throws: VersionedFileError.self) { try Self.file(in: unreadable).replace(with: Self.journal) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).isEmpty)
        #expect(try Self.names(in: unreadable) == ["journal.json"])
    }

    @Test("A file that cannot be read is told apart from a broken one and is kept")
    func unreadable() throws {
        let temp = try TempFolder()
        _ = try temp.folder("journal.json")
        let found = Self.file(in: temp).read()
        guard case .unreadable = found else { Issue.record("read a folder: \(found)"); return }
        #expect(found.keepsFile)
    }

    @Test("A readable file keeps the bytes its writer made with the version a member of the content")
    func readableBytes() throws {
        let temp = try TempFolder()
        let file = VersionedFile<Journal>(url: temp.url.appending(path: "journal.json"), versions: Two.self)
        try file.write(Self.journal)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let before = try encoder.encode(
            JournalWithVersion(version: 2, head: 7, path: "/Users/dev/a.json", at: Self.journal.at)
        )
        #expect(try Data(contentsOf: file.url) == before)
    }

    @Test("A compact file keeps JSONEncoder's bytes as they come, its dates as their writer set")
    func compactBytes() throws {
        let temp = try TempFolder()
        let file = VersionedFile<Journal>(
            url: temp.url.appending(path: "journal.json"),
            versions: Two.self,
            coding: .compact.dates(.secondsSince2001)
        )
        try file.write(Self.journal)

        let encoder = JSONEncoder()
        let before = try encoder.encode(
            JournalWithVersion(version: 2, head: 7, path: "/Users/dev/a.json", at: Self.journal.at)
        )
        let written = try Data(contentsOf: file.url)
        let text = try String(contentsOf: file.url, encoding: .utf8)
        // Without sorted keys JSONEncoder sets no order, so only the bytes' kind and the values are compared.
        #expect(!text.contains("\n"))
        #expect(text.contains(#""path":"\/Users\/dev\/a.json""#))
        #expect(text.contains(#""at":-978306200"#))
        let object = try JSONSerialization.jsonObject(with: written) as? NSDictionary
        #expect(object == (try JSONSerialization.jsonObject(with: before) as? NSDictionary))
        #expect(file.read().content == Self.journal)
    }
}
