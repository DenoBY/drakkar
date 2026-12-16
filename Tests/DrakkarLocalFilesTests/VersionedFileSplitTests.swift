import DrakkarLocalFiles
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

/// A file split off another, the kind of a file by its version, and the reads made for a change or by a reader of
/// another process's file.
struct VersionedFileSplitTests {
    private struct Whole: Codable, Sendable, Equatable {
        var cache: [String]
    }

    private struct Part: Codable, Sendable, Equatable {
        var notes: [String]
    }

    /// The file that held the user's notes until version 3, a cache after.
    private enum WholeVersions: Int, DataFileVersions {
        case v2 = 2
        case v3 = 3
        static let kind = DataFileKind.cache
        static func kind(ofVersion version: Int) -> DataFileKind {
            version < Self.v3.rawValue ? .userData : .cache
        }
        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v2: .object(["cache": file["cache"] ?? .array([])])
            case .v3: nil
            }
        }
    }

    private enum PartVersions: Int, DataFileVersions {
        case v2 = 2
        case v3 = 3
        static let kind = DataFileKind.userData
        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v2: .object(["notes": file["notes"] ?? .array([])])
            case .v3: nil
            }
        }
    }

    private static let before = Data(#"{"cache":["a"],"notes":["kept"],"version":2}"#.utf8)

    private static func files(in folder: URL) -> (whole: VersionedFile<Whole>, part: VersionedFile<Part>) {
        let whole = folder.appending(path: "whole.json")
        return (
            VersionedFile(url: whole, versions: WholeVersions.self, replacesNewer: true),
            VersionedFile(
                url: folder.appending(path: "part.json"),
                versions: PartVersions.self,
                splitFrom: DataFileSplit(whole, ownSince: WholeVersions.v3.rawValue)
            )
        )
    }

    @Test("A file split off another reads the other's older version through its own steps until it has its own")
    func aSplitFileReadsTheFileItCameFrom() throws {
        let folder = try TempFolder()
        let (whole, part) = Self.files(in: folder.url)
        try Self.before.write(to: whole.url)

        guard case (.content(let notes, 2), true) = part.readNotingSplit() else {
            Issue.record("The part did not read from the file it was split off: \(part.read())")
            return
        }
        #expect(notes == Part(notes: ["kept"]))
        try part.write(notes)
        try whole.write(Whole(cache: ["a"]))

        #expect(part.read().content == Part(notes: ["kept"]))
        #expect(whole.read().content == Whole(cache: ["a"]))
        #expect(try Data(contentsOf: folder.url.appending(path: "whole.v2.json")) == Self.before)
        try part.remove()
        guard case .missing = part.read() else {
            Issue.record("The part read the file it came from at the version after the split")
            return
        }
    }

    /// A file released with its own numbers before it was split off: version 1 kept `notes`, 2 calls them `lines`.
    private enum OwnVersions: Int, DataFileVersions {
        case v1 = 1
        case v2 = 2
        static let kind = DataFileKind.userData
        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: .object(["lines": file["notes"] ?? .array([])])
            case .v2: nil
            }
        }
    }

    private struct Lines: Codable, Sendable, Equatable {
        var lines: [String]
    }

    /// The part of `whole.json` of version 2 that becomes a file numbered on its own.
    private static func ownFile(in folder: URL) -> VersionedFile<Lines> {
        VersionedFile(
            url: folder.appending(path: "lines.json"),
            versions: OwnVersions.self,
            splitFrom: DataFileSplit(folder.appending(path: "whole.json"), version: 2, readsAs: 1) { whole in
                .object(["notes": .array(whole["notes"]?.arrayValue ?? [])])
            }
        )
    }

    @Test("A file numbered on its own reads its part of the other's version as its own version, then its own file")
    func aFileOfItsOwnNumbersReadsItsPart() throws {
        let folder = try TempFolder()
        let file = Self.ownFile(in: folder.url)
        let whole = folder.url.appending(path: "whole.json")
        try Self.before.write(to: whole)

        guard case (.content(let lines, 1), true) = file.readNotingSplit() else {
            Issue.record("The part did not read as version 1 from the file it was split off: \(file.read())")
            return
        }
        #expect(lines == Lines(lines: ["kept"]))
        #expect(file.version(splitFrom: 2) == 1 && file.version(splitFrom: 3) == nil)
        guard case .content(lines, 1) = file.readLeavingOlder() else {
            Issue.record("A reader did not read the part")
            return
        }
        try file.write(Lines(lines: ["mine"]))
        guard case (.content(let own, 2), false) = file.readNotingSplit() else {
            Issue.record("The file of its own did not win: \(file.read())")
            return
        }
        #expect(own == Lines(lines: ["mine"]))
        #expect(try Data(contentsOf: whole) == Self.before)
    }

    @Test("A file numbered on its own reads none of the other's other versions, and an absent part as empty")
    func aFileOfItsOwnNumbersReadsOnlyItsVersion() throws {
        let folder = try TempFolder()
        let file = Self.ownFile(in: folder.url)
        let whole = folder.url.appending(path: "whole.json")
        try Data(#"{"cache":[],"notes":["later"],"version":3}"#.utf8).write(to: whole)
        guard case (.missing, false) = file.readNotingSplit() else {
            Issue.record("The part read a version after the split: \(file.read())")
            return
        }
        try Data(#"{"cache":[],"version":2}"#.utf8).write(to: whole)
        guard case (.content(Lines(lines: []), 1), true) = file.readNotingSplit() else {
            Issue.record("An absent part did not read as empty: \(file.read())")
            return
        }
    }

    @Test("A file of a version that held the user's data is set aside when older than the bound, though a cache now")
    func aVersionsKindDecidesWhatBecomesOfAnOlderFile() throws {
        let folder = try TempFolder()
        let (whole, _) = Self.files(in: folder.url)
        let older = Data(#"{"cache":[],"notes":["kept"],"version":1}"#.utf8)
        try older.write(to: whole.url)

        guard case .missing = whole.read() else {
            Issue.record("A file older than the bound did not read as missing")
            return
        }
        #expect(try Data(contentsOf: folder.url.appending(path: "whole.v1.old.json")) == older)
        #expect(whole.kind == .cache && whole.kind(ofVersion: 1) == .userData)
    }

    @Test("A reader leaves an older file where it is; a change sets it aside and a broken one too")
    func aReaderLeavesAnOlderFileAndAChangeSetsAside() throws {
        let folder = try TempFolder()
        let (_, part) = Self.files(in: folder.url)
        let older = Data(#"{"notes":["old"],"version":1}"#.utf8)
        try older.write(to: part.url)

        guard case .older(1) = part.readLeavingOlder() else {
            Issue.record("A reader did not see the older file as older")
            return
        }
        #expect(try Data(contentsOf: part.url) == older)
        try part.update(from: Part(notes: [])) { $0.notes.append("new") }
        #expect(try Data(contentsOf: folder.url.appending(path: "part.v1.old.json")) == older)
        #expect(part.read().content == Part(notes: ["new"]))

        let broken = Data(#"{"version":3,"notes":"#.utf8)
        try broken.write(to: part.url)
        #expect(try part.contentToChange() == nil)
        #expect(try Data(contentsOf: folder.url.appending(path: "part.broken.json")) == broken)
    }

    @Test("A change refuses a newer file and leaves it as it is")
    func aChangeRefusesANewerFile() throws {
        let folder = try TempFolder()
        let (_, part) = Self.files(in: folder.url)
        let newer = Data(#"{"notes":[],"version":4}"#.utf8)
        try newer.write(to: part.url)

        #expect(throws: VersionedFileError.newer(version: 4)) {
            try part.update(from: Part(notes: [])) { $0.notes.append("new") }
        }
        #expect(try Data(contentsOf: part.url) == newer)
    }
}
