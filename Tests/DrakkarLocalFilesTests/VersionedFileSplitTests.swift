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

        guard case .content(let notes, 2) = part.read() else {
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
