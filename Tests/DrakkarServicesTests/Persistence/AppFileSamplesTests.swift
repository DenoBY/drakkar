import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

/// The app's data files as it wrote them before ``VersionedFile``: each reads from those bytes and is written back as
/// the same bytes; one a newer Drakkar wrote is neither read nor written over.
@Suite("App data files: the samples")
struct AppFileSamplesTests {
    private static let moment = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private static func text(of file: URL) throws -> String? {
        String(bytes: try Data(contentsOf: file), encoding: .utf8)
    }

    /// The encoder of the app's readable files before ``VersionedFile``.
    private static func readable(_ value: some Encodable) throws -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(bytes: try encoder.encode(value), encoding: .utf8)
    }

    @Test("settings.json reads as written and is saved as the same bytes; a newer one stays as it is")
    func settings() async throws {
        let temp = try TempFolder()
        let file = temp.url.appending(path: "settings.json")
        guard case .object(var fields) = try JSONValue(encoding: Settings()) else { return }
        fields["version"] = .number(2)
        let sample = try #require(try Self.readable(JSONValue.object(fields)))
        try temp.write(sample, to: "settings.json")
        let store = FileSettingsStore(file: file)
        let settings = await store.load()
        try await store.save(settings)
        #expect(try Self.text(of: file) == sample)

        let newer = #"{"version":3}"#
        try temp.write(newer, to: "settings.json")
        let other = FileSettingsStore(file: file)
        _ = await other.load()
        try await other.save(Settings())
        #expect(try Self.text(of: file) == newer)
    }

    @Test("The journal of connection calls reads as written, a note adds to it in one sorted line")
    func connectionCalls() async throws {
        let temp = try TempFolder()
        let journal = ConnectionServices.callJournal(of: AppSupportFolder(url: temp.url))
        let sample = #"{"shop\/db":{"at":"2026-05-07T08:53:20Z","caller":"claude in shop"}}"#
        try temp.write(sample, to: "connection-calls.json")
        let at = Date(timeIntervalSince1970: 1_778_144_000)
        let shop = ConnectionCallRecord(at: at, failure: nil, caller: "claude in shop")
        #expect(journal.records() == ["shop/db": shop])

        await journal.note("logs", failure: nil, caller: "x", at: Date(timeIntervalSince1970: 1_778_144_100))
        #expect(
            try Self.text(of: journal.file)
                == #"{"logs":{"at":"2026-05-07T08:55:00Z","caller":"x"},"shop\/db":{"at":"2026-05-07T08:53:20Z","caller":"claude in shop"}}"#
        )

        let newer = #"{"logs":{"at":"2026-05-07T08:55:00Z"},"version":2}"#
        try Data(newer.utf8).write(to: journal.file)
        #expect(journal.records().isEmpty)
        await journal.note("logs", failure: nil, caller: nil, at: Self.moment)
        #expect(try Self.text(of: journal.file) == newer)
    }

    @Test("The renames waiting for servers read as written and are kept as the same bytes, 0600")
    func signInRenames() throws {
        let temp = try TempFolder()
        let queue = SignInRenameQueue(folder: AppSupportFolder(url: temp.url))
        let renames = ["dev-1": [ConnectionRename(from: "ops/db", to: "db")]]
        let sample = try #require(try Self.readable(renames))
        try temp.write(sample, to: SignInRenameQueue.fileName)
        #expect(queue.load() == renames)
        try FileManager.default.removeItem(at: queue.file)
        queue.save(renames)
        #expect(try Self.text(of: queue.file) == sample)
        let mode = try FileManager.default.attributesOfItem(atPath: queue.file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test("flow-approvals.json reads as written and an Allow adds to it; a newer one approves nothing, kept")
    func flowApprovals() throws {
        let temp = try TempFolder()
        let folder = AppSupportFolder(url: temp.url)
        let sample = """
            {
              "approved" : [
                "a1"
              ],
              "changedBy" : {
                "b2" : "claude"
              },
              "version" : 1
            }
            """
        try temp.write(sample, to: FlowApprovals.fileName)
        var approvals = FlowApprovals.read(folder: folder)
        #expect(approvals.keys == ["a1"])
        #expect(approvals.changedBy == ["b2": "claude"])
        try approvals.approve("b2")
        let approved = """
            {
              "approved" : [
                "a1",
                "b2"
              ],
              "version" : 1
            }
            """
        #expect(try Self.text(of: temp.url.appending(path: FlowApprovals.fileName)) == approved)

        let newer = #"{"approved":["c3"],"version":2}"#
        try temp.write(newer, to: FlowApprovals.fileName)
        var other = FlowApprovals.read(folder: folder)
        #expect(other.keys.isEmpty)
        #expect(throws: PersistenceError.self) { try other.approve("d4") }
        #expect(try Self.text(of: temp.url.appending(path: FlowApprovals.fileName)) == newer)
    }

    @Test("flow-activity.json reads as written and is written back the same")
    func flowActivity() throws {
        let temp = try TempFolder()
        let folder = AppSupportFolder(url: temp.url)
        let sample = """
            {
              "flows" : {
                "default" : {
                  "active" : [
                    "reviewer"
                  ],
                  "armed" : [
                    "reviewer "
                  ]
                }
              },
              "version" : 1
            }
            """
        try temp.write(sample, to: FlowActivity.fileName)
        let activity = try #require(FlowActivity.read(folder: folder))
        #expect(activity.flows["default"]?.active == ["reviewer"])
        try FileManager.default.removeItem(at: temp.url.appending(path: FlowActivity.fileName))
        try activity.write(folder: folder)
        #expect(try Self.text(of: temp.url.appending(path: FlowActivity.fileName)) == sample)

        try temp.write(#"{"flows":{},"version":2}"#, to: FlowActivity.fileName)
        #expect(FlowActivity.read(folder: folder) == nil)
        #expect(throws: PersistenceError.self) { try activity.write(folder: folder) }
    }

    @Test("Broken flow approvals are set aside, not written over; unreadable ones are kept and refuse an Allow")
    func flowApprovalsNotWrittenOver() throws {
        let temp = try TempFolder()
        let folder = AppSupportFolder(url: temp.url)
        let broken = #"{"approved":"a1","version":1}"#
        try temp.write(broken, to: FlowApprovals.fileName)
        var approvals = FlowApprovals.read(folder: folder)
        #expect(approvals.keys.isEmpty)
        let aside = temp.url.appending(path: "flow-approvals.broken.json")
        #expect(try Self.text(of: aside) == broken)
        try approvals.approve("b2")
        #expect(FlowApprovals.read(folder: folder).keys == ["b2"])
        #expect(try Self.text(of: aside) == broken)

        let other = try TempFolder()
        let blocked = other.url.appending(path: FlowApprovals.fileName)
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: false)
        var unreadable = FlowApprovals.read(folder: AppSupportFolder(url: other.url))
        #expect(throws: PersistenceError.self) { try unreadable.approve("c3") }
        #expect(throws: PersistenceError.self) { try unreadable.recordChange("c3", by: "claude") }
        #expect(FilePaths.isFolder(blocked))
    }

    @Test("A broken flow-activity.json is set aside before the activity is written")
    func flowActivityBroken() throws {
        let temp = try TempFolder()
        let folder = AppSupportFolder(url: temp.url)
        try temp.write("not json", to: FlowActivity.fileName)
        #expect(FlowActivity.read(folder: folder) == nil)
        try FlowActivity(flows: []).write(folder: folder)
        #expect(try Self.text(of: temp.url.appending(path: "flow-activity.broken.json")) == "not json")
        #expect(FlowActivity.read(folder: folder) == FlowActivity(flows: []))
    }

    @Test("A history folder's .authors.json reads as written and is written back the same")
    func flowVersionAuthors() throws {
        let temp = try TempFolder()
        let sample = """
            {
              "current" : {
                "by" : "claude",
                "digest" : "ab12"
              },
              "version" : 1,
              "versions" : {
                "2026-05-07T08-53-20.000Z" : "user"
              }
            }
            """
        try temp.write(sample, to: FlowVersionAuthors.fileName)
        let authors = FlowVersionAuthors.read(in: temp.url)
        #expect(authors.current?.by == "claude")
        #expect(authors.versions == ["2026-05-07T08-53-20.000Z": "user"])
        try FileManager.default.removeItem(at: temp.url.appending(path: FlowVersionAuthors.fileName))
        authors.write(in: temp.url)
        #expect(try Self.text(of: temp.url.appending(path: FlowVersionAuthors.fileName)) == sample)

        try temp.write(#"{"versions":{"x":"user"},"version":2}"#, to: FlowVersionAuthors.fileName)
        #expect(FlowVersionAuthors.read(in: temp.url) == FlowVersionAuthors())
    }
}
