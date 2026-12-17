import DrakkarLocalFiles
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// The automations' files of the data folder as the app has always written them: the host reads each sample and,
/// changing nothing, writes the very same bytes back.
@Suite("Automation files: the app's samples")
struct AutomationFileSamplesTests {
    private static let id = UUID(
        uuid: (0x6F, 0x1C, 0x2A, 0x9E, 0x3B, 0x7D, 0x4E, 0x0A, 0x9C, 0x55, 0x1D, 0x2E, 0x3F, 0x4A, 0x5B, 0x6C)
    )
    private static let key = "6f1c2a9e-3b7d-4e0a-9c55-1d2e3f4a5b6c"

    static let ticks = """
        {
          "enabled" : [
            "\(key)"
          ],
          "ticked_at" : {
            "\(key)" : "2026-11-10T08:30:00Z"
          },
          "version" : 1
        }
        """

    static let approvals = """
        {
          "approved" : {
            "\(key)" : {
              "files" : [
                {
                  "digest" : "abc",
                  "executable" : false,
                  "path" : "PROMPT.md"
                }
              ],
              "hash" : "h1",
              "runs" : [
                {
                  "kind" : "tool",
                  "value" : "bash"
                }
              ],
              "slug" : "logs"
            }
          },
          "version" : 1
        }
        """

    static let schedule = """
        {
          "automations" : {
            "\(key)" : {
              "last_run" : "2026-11-10T09:00:00Z",
              "since" : "2026-11-10T09:00:00Z"
            }
          },
          "version" : 1
        }
        """

    static let mode = """
        {
          "mode" : "while_open",
          "version" : 1
        }
        """

    static let notices = """
        {
          "hashes" : {
            "\(key)" : "h2"
          },
          "version" : 1
        }
        """

    private func roundTrip<Value>(_ sample: String, _ file: AutomationStateFile<Value>) throws -> Value {
        try Data(sample.utf8).write(to: file.url)
        let value = file.read()
        try file.update { _ in }
        #expect(String(bytes: try Data(contentsOf: file.url), encoding: .utf8) == sample)
        return value
    }

    @Test("the ticks, approvals, schedule, mode and notices read as written and write back byte for byte")
    func stateFiles() throws {
        let temp = try TempFolder()
        let places = AutomationPlaces(folder: temp.url)

        let ticks = try roundTrip(Self.ticks, places.ticks)
        #expect(ticks.contains(Self.id))
        #expect(ticks.moment(of: Self.id) == Date(timeIntervalSince1970: 1_794_299_400))

        let approvals = try roundTrip(Self.approvals, places.approvals)
        let allowed = try #require(approvals[Self.id])
        #expect(allowed.hash == "h1" && allowed.slug == "logs")
        #expect(allowed.files == [.init(path: "PROMPT.md", executable: false, digest: "abc")])
        #expect(allowed.runs == [AutomationRunItem(kind: .tool, value: "bash")])

        let times = try roundTrip(Self.schedule, places.schedule)
        #expect(times[Self.id].lastRun == Date(timeIntervalSince1970: 1_794_301_200))

        #expect(try roundTrip(Self.mode, places.mode).mode == .whileOpen)
        #expect(try roundTrip(Self.notices, places.changeNotices)[Self.id] == "h2")
        #expect(try roundTrip(Self.notices, places.appChangeNotices)[Self.id] == "h2")
    }

    @Test("a request the app wrote is taken, and one the host writes reads the same way")
    func requests() throws {
        let temp = try TempFolder()
        let folder = AutomationRequestFolder(places: AutomationPlaces(folder: temp.url), log: DrakkarLog.silent)
        let request = UUID()
        let written = """
            {"id":"\(request.uuidString)","createdAt":"2026-11-10T08:30:00Z",\
            "action":{"runNow":{"automationID":"\(Self.id.uuidString)"}}}
            """
        try temp.write(written, to: "automation-requests/\(request.uuidString.lowercased()).json")
        let taken = try #require(folder.pending().first)
        #expect(taken.id == request && taken.action == .runNow(automationID: Self.id))
        #expect(taken.createdAt == Date(timeIntervalSince1970: 1_794_299_400))

        folder.remove(taken)
        let answer = try folder.submit(.answer(itemID: Self.id, label: "Yes"), now: Date(timeIntervalSince1970: 0))
        #expect(folder.pending() == [answer])
    }

    @Test("an unreadable state file is set aside before the first write, and reads as empty")
    func brokenStateFile() throws {
        let temp = try TempFolder()
        let places = AutomationPlaces(folder: temp.url)
        try Data("not json".utf8).write(to: places.ticks.url)
        #expect(places.ticks.read().enabled.isEmpty)
        try places.ticks.update { $0.set(true, for: Self.id, at: Date(timeIntervalSince1970: 0)) }
        let aside = temp.url.appending(path: "automation-enabled.broken.json")
        #expect(String(bytes: try Data(contentsOf: aside), encoding: .utf8) == "not json")
        #expect(places.ticks.read().contains(Self.id))
    }

    @Test("an Inbox item of a kind a newer Drakkar wrote is left out and as it is; the others read")
    func newerInboxItem() throws {
        let folder = try TempFolder()
        let inbox = InboxFolder(folder: folder.url)
        let item = InboxItem(
            id: UUID(),
            automationID: Self.id,
            automationName: "Logs",
            createdAt: Date(timeIntervalSince1970: 1_800_000_000),
            title: "Errors today",
            kind: .digest
        )
        try inbox.write(item)
        let newer = """
            {"id": "\(UUID().uuidString)", "automation_id": "\(Self.key)", "automation_name": "Logs",
             "created_at": "2027-01-01T00:00:00Z", "title": "Pick one", "kind": "poll", "choices": ["a", "b"]}
            """
        let newerFile = inbox.url.appending(path: "\(UUID().uuidString.lowercased()).json")
        try Data(newer.utf8).write(to: newerFile)

        #expect(inbox.all() == [item])
        #expect(try String(contentsOf: newerFile, encoding: .utf8) == newer)
    }

    @Test("the files kept beside an Inbox item are hidden and never read as items; only a change sets one aside")
    func keptBesideInboxItem() async throws {
        let folder = try TempFolder()
        let inbox = InboxFolder(folder: folder.url)
        let item = InboxItem(
            id: UUID(),
            automationID: Self.id,
            automationName: "Logs",
            createdAt: Date(timeIntervalSince1970: 1_800_000_000),
            title: "Errors today",
            kind: .digest
        )
        try inbox.write(item)
        let file = inbox.stored(inbox.url.appending(path: "\(item.id.uuidString.lowercased()).json"))
        let written = try Data(contentsOf: file.url)
        for mark in ["v1", "v1.old", "broken"] {
            let kept = file.sibling(marked: mark)
            #expect(kept.lastPathComponent.hasPrefix("."))
            try written.write(to: kept)
        }
        let older = UUID().uuidString.lowercased()
        let olderFile = inbox.stored(inbox.url.appending(path: "\(older).json"))
        var stated = try JSONDecoder().decode(JSONValue.self, from: written).objectValue ?? [:]
        stated["version"] = .number(0)
        stated["id"] = .string(older)
        try JSONEncoder().encode(JSONValue.object(stated)).write(to: olderFile.url)

        let olderBytes = try Data(contentsOf: olderFile.url)
        #expect(inbox.all() == [item])
        #expect(try Data(contentsOf: olderFile.url) == olderBytes)
        let olderID = try #require(UUID(uuidString: older))
        #expect(try await inbox.update(olderID) { $0.title = "Changed" } == nil)
        #expect(try Data(contentsOf: olderFile.sibling(marked: "v0.old")) == olderBytes)
        #expect(inbox.all() == [item])
    }
}
