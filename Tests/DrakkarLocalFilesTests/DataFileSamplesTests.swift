import DrakkarLocalFiles
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

/// ``DataFileSamples`` on a kind of two versions: the older release's sample is upgraded and copied aside once, the
/// newer one reads as it is; with the older version deleted, the older sample is set aside.
struct DataFileSamplesTests {
    private struct Note: Codable, Sendable {
        var body: String
        var tags: [String]
    }

    /// Version 1 named the body `text`.
    private enum TextToBody: Int, DataFileVersions {
        case v1 = 1
        case v2

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1:
                guard case .object(var object) = file else { return file }
                object["body"] = object.removeValue(forKey: "text")
                return .object(object)
            case .v2:
                return nil
            }
        }
    }

    private enum FromTwo: Int, DataFileVersions {
        case v2 = 2

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v2: nil
            }
        }
    }

    private enum CacheFromTwo: Int, DataFileVersions {
        case v2 = 2

        static let kind = DataFileKind.cache

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v2: nil
            }
        }
    }

    /// The samples of two releases: version 1, then version 2.
    private static func releases() throws -> TempFolder {
        let fixtures = try TempFolder()
        try fixtures.write(
            """
            {
              "tags" : [
                "a",
                "b"
              ],
              "text" : "first",
              "version" : 1
            }
            """,
            to: "v0.4.0/note.json"
        )
        try fixtures.write(
            """
            {
              "body" : "second",
              "tags" : [
                "c"
              ],
              "version" : 2
            }
            """,
            to: "v0.10.0/note.json"
        )
        return fixtures
    }

    @Test("A sample of an older version read is upgraded and copied aside once; the current one round-trips")
    func olderVersionUpgraded() async throws {
        let fixtures = try Self.releases()
        let samples = DataFileSamples.of("note.json") { folder -> VersionedFile<Note> in
            VersionedFile(url: folder.appending(path: "note.json"), versions: TextToBody.self)
        }
        try await samples.check(in: fixtures.url)
    }

    @Test("With the oldest version deleted, its sample is set aside, or rebuilt for a cache")
    func deletedVersionSetAside() async throws {
        let fixtures = try Self.releases()
        let user = DataFileSamples.of("note.json") { folder -> VersionedFile<Note> in
            VersionedFile(url: folder.appending(path: "note.json"), versions: FromTwo.self)
        }
        try await user.check(in: fixtures.url)
        let cache = DataFileSamples.of("note.json") { folder -> VersionedFile<Note> in
            VersionedFile(url: folder.appending(path: "note.json"), versions: CacheFromTwo.self)
        }
        try await cache.check(in: fixtures.url)
    }

    @Test("Keys in snake_case or on Id and dates in seconds since 2001 are told, paths and small numbers are not")
    func oldLayout() throws {
        let file: JSONValue = [
            "saved_at": 800_000_000, "hostId": "a", "sessionID": "b", "id": "c", "at": "2026-05-09T06:13:20Z",
            "/srv/my_code": ["millis": 1_778_307_200_000, "size": 400_000_000, "dates": [788_263_200.5]],
            "SHOP_TOKEN": true,
        ]
        let old = OldLayout(in: [file])
        #expect(old.keys == ["saved_at", "hostId"])
        #expect(old.dates == [800_000_000, 788_263_200.5])
    }
}
