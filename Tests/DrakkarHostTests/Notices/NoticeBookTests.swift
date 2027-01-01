import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite("The host's journal of notices")
struct NoticeBookTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// Every notice standing, page after page from the start.
    func standing(in book: NoticeBook) -> [HostNotice] {
        var page = book.page(after: nil)
        var notices = page.notices
        while page.more {
            page = book.page(after: page.position)
            notices += page.notices
        }
        return notices
    }

    func notice(_ kind: HostNotice.Kind, _ subject: String) -> HostNotice {
        HostNotice(at: Timestamp(now), kind: kind, subject: subject)
    }

    @Test("A notice takes the next place and replaces the one of its subject; a page tells what changed after a place")
    func postAndPage() throws {
        let book = NoticeBook(folder: nil, log: DrakkarLog.silent)
        let first = book.post(notice(.needsYou, "agent:a"))
        guard case .posted(let asked) = try #require(first.first) else {
            Issue.record("Not posted")
            return
        }
        #expect(asked.seq == 1)
        let replaced = book.post(notice(.done, "agent:a"))
        #expect(replaced.first == .dismissed(ids: [asked.id], seq: 2))
        #expect(replaced.last?.seq == 3)
        _ = book.post(notice(.needsYou, "agent:b"))

        let all = book.page(after: nil)
        #expect(all.complete && !all.more && all.position.seq == 4)
        #expect(all.notices.map(\.kind) == [.done, .needsYou])
        #expect(all.summary == NoticeSummary(events: 2, waiting: 1))

        let since = book.page(after: NoticePosition(journal: all.position.journal, seq: 1))
        #expect(!since.complete)
        #expect(since.notices.map(\.seq) == [3, 4])
        #expect(since.dismissed == [asked.id])
        #expect(since.summary == all.summary)
        // A place past the head, or of another journal, is not this journal's: the client gets all.
        #expect(book.page(after: NoticePosition(journal: all.position.journal, seq: 99)).complete)
        #expect(book.page(after: NoticePosition(journal: UUID(), seq: 1)).complete)
    }

    @Test("Dismissing takes a place; a notice already gone is no change")
    func dismiss() {
        let book = NoticeBook(folder: nil, log: DrakkarLog.silent)
        _ = book.post(notice(.done, "agent:a"))
        let id = book.page(after: nil).notices[0].id
        #expect(book.dismissByClient([id]) == .dismissed(ids: [id], seq: 2))
        #expect(book.dismissByClient([id]) == nil)
        #expect(book.dismiss(subject: "agent:a") == nil)
        let journal = book.page(after: nil).position.journal
        #expect(book.page(after: NoticePosition(journal: journal, seq: 1)).dismissed == [id])
        #expect(book.page(after: nil).notices.isEmpty)
    }

    @Test("A page tells whose news the user saw on a client, not what the host itself took back")
    func seen() throws {
        let book = NoticeBook(folder: nil, log: DrakkarLog.silent)
        let notices = ["a", "b"].map { agent in
            var notice = notice(.done, "agent:\(agent)")
            notice.agentID = agent
            return notice
        }
        for notice in notices { _ = book.post(notice) }
        let before = book.page(after: nil).position
        _ = book.dismissByClient([notices[0].id])
        _ = book.dismiss(subject: "agent:b")
        let page = book.page(after: before)
        #expect(page.dismissed == notices.map(\.id))
        #expect(page.seen == [SeenNotice(id: notices[0].id, agentID: "a")])
        let older = #"{"id":"\#(UUID())","seq":4}"#
        let read = try JSONDecoder().decode(NoticeJournalFile.Dismissal.self, from: Data(older.utf8))
        #expect(read.seenAgent == nil)
    }

    @Test("The journal outlives the host: its places go on from where they were")
    func outlivesTheHost() throws {
        let folder = try LocalDisk().makeFolder(named: "drakkar-notices")
        defer { try? FileManager.default.removeItem(at: folder) }
        let book = NoticeBook(folder: folder, log: DrakkarLog.silent)
        _ = book.post(notice(.done, "agent:a"))
        _ = book.post(notice(.machine, HostNotice.subject(of: .agentLogin)))
        let attributes = try FileManager.default.attributesOfItem(
            atPath: folder.appending(path: NoticeBook.fileName).path(percentEncoded: false)
        )
        #expect((attributes[.posixPermissions] as? Int) == 0o600)

        let again = NoticeBook(folder: folder, log: DrakkarLog.silent)
        #expect(again.page(after: nil) == book.page(after: nil))
        let next = again.post(notice(.done, "agent:b"))
        #expect(next.last?.seq == 3)
    }

    @Test("A file that does not read is set aside, and the journal starts empty")
    func brokenFile() throws {
        let folder = try LocalDisk().makeFolder(named: "drakkar-notices")
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("{".utf8).write(to: folder.appending(path: NoticeBook.fileName))
        let book = NoticeBook(folder: folder, log: DrakkarLog.silent)
        #expect(book.page(after: nil).notices.isEmpty)
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "notices.broken.json").path))
    }

    @Test("A journal of a newer Drakkar is neither read nor written over: the host keeps its notices in memory")
    func newerFile() throws {
        let folder = try LocalDisk().makeFolder(named: "drakkar-notices")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: NoticeBook.fileName)
        let journal = UUID().uuidString
        let newer = #"{"version": 2, "id": "\#(journal)", "head": 7, "floor": 0, "notices": [], "dismissed": []}"#
        try Data(newer.utf8).write(to: file)
        let book = NoticeBook(folder: folder, log: DrakkarLog.silent)
        #expect(book.page(after: nil).position.seq == 0)
        _ = book.post(notice(.done, "agent:a"))
        #expect(book.page(after: nil).notices.map(\.subject) == ["agent:a"])
        #expect(try String(contentsOf: file, encoding: .utf8) == newer)
    }

    @Test("Notices of long texts come a page within a frame at a time, and an ask's subject is cut")
    func pagesFitAFrame() throws {
        let book = NoticeBook(folder: nil, log: DrakkarLog.silent)
        let wide = String(repeating: "\u{1F600}", count: 5000)
        for index in 0..<NoticeBook.pageLimit {
            let ask = AgentAsk.Draft(verb: .run, subject: .command("cat <<EOF\n" + wide))
            _ = book.post(
                HostNotice(at: Timestamp(now), kind: .needsYou, subject: "agent:\(index)", body: wide, ask: ask)
            )
        }
        let first = book.page(after: nil)
        #expect(first.more && first.notices.count < NoticeBook.pageLimit)
        #expect(try JSONEncoder().encode(first).count <= Frame.maximumRPCBytes)
        let ask = try #require(first.notices.first?.ask)
        guard case .command(let command) = ask.subject else {
            Issue.record("Not a command")
            return
        }
        #expect(command.count == HostNotice.askLimit && command.hasPrefix("cat <<EOF") && command.hasSuffix("…"))
        #expect(standing(in: book).count == NoticeBook.pageLimit)
    }

    @Test("Past its limits the journal drops the oldest notice, and a client from before what it remembers gets all")
    func limits() {
        let book = NoticeBook(folder: nil, log: DrakkarLog.silent)
        for index in 0...NoticeBook.standingLimit {
            _ = book.post(notice(.done, "agent:\(index)"))
        }
        let all = standing(in: book)
        #expect(all.count == NoticeBook.standingLimit)
        #expect(all.first?.subject == "agent:1")
        #expect(book.page(after: nil).notices.count == NoticeBook.pageLimit)
        #expect(book.page(after: nil).summary.events == NoticeBook.standingLimit)
        for notice in all {
            _ = book.dismissByClient([notice.id])
        }
        for index in 0..<NoticeBook.dismissalLimit {
            _ = book.post(notice(.done, "more:\(index)"))
            _ = book.dismiss(subject: "more:\(index)")
        }
        let head = book.page(after: nil).position
        #expect(book.page(after: NoticePosition(journal: head.journal, seq: 1)).complete)
        #expect(!book.page(after: NoticePosition(journal: head.journal, seq: head.seq - 1)).complete)
    }
}

@Suite("The notices of an agent's turn")
struct TurnNoticesTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func turn(_ status: AgentStatus, reachedLimit: Bool = false) -> AgentTurn {
        var turn = AgentTurn()
        turn.status = status
        turn.reachedLimit = reachedLimit
        return turn
    }

    func told(_ before: AgentStatus, _ after: AgentStatus, reachedLimit: Bool = false) -> AgentNotices.Told {
        var after = turn(after, reachedLimit: reachedLimit)
        var marks = AgentNotices.Marks()
        return AgentNotices.told(from: before, to: &after, marks: &marks)
    }

    @Test("A question, a turn done, failed or at its own limit each tell; work again, or a denial, takes it back")
    func kinds() {
        #expect(told(.working, .done) == .notice(.done))
        #expect(told(.working, .needsYou) == .notice(.needsYou))
        #expect(told(.working, .error) == .notice(.failed))
        #expect(told(.working, .limit(resetsAt: nil), reachedLimit: true) == .notice(.limit))
        #expect(told(.done, .working) == .noticeOver)
        #expect(told(.needsYou, .waiting(agents: 1)) == .noticeOver)
        #expect(told(.needsYou, .idle) == .noticeOver)
    }

    @Test("A status told once is not told again; a done with no turn before it, or a limit not its own, tells none")
    func onlyChanges() {
        #expect(told(.done, .done) == .nothing)
        #expect(told(.needsYou, .needsYou) == .nothing)
        #expect(told(.idle, .done) == .nothing)
        #expect(told(.working, .limit(resetsAt: nil)) == .nothing)
        #expect(told(.working, .idle) == .nothing)
    }

    @Test("The limit is taken as the window takes its pane's: told once")
    func limitTaken() {
        var after = turn(.limit(resetsAt: nil), reachedLimit: true)
        var marks = AgentNotices.Marks()
        #expect(AgentNotices.told(from: .working, to: &after, marks: &marks) == .notice(.limit))
        #expect(!after.reachedLimit)
    }

    @Test("A turn the reports of its workspaces woke ends without news, and takes the mark")
    func wokenByReports() {
        var after = turn(.done)
        var marks = AgentNotices.Marks(wokenByReports: true)
        #expect(AgentNotices.told(from: .working, to: &after, marks: &marks) == .nothing)
        #expect(!marks.wokenByReports)
    }

    @Test("A notice carries what the event said, kept to its start, and a question what it asks")
    func words() {
        func notice(_ kind: AgentEvent.Kind, _ told: HostNotice.Kind) -> HostNotice? {
            let event = AgentEvent(agent: .claude, paneID: "p", sessionID: "s", kind: kind)
            return AgentNotices.outcome(
                of: .notice(told),
                agent: ("p", .claude),
                turn: turn(.done),
                event: event,
                at: now
            ).posted.first
        }
        #expect(notice(.turnEnded(lastMessage: "Done.", work: nil), .done)?.body == "Done.")
        #expect(
            notice(.turnFailed(error: "server_error", details: "500", lastMessage: nil, work: nil), .failed)?.body
                == "500"
        )
        let long = notice(.turnEnded(lastMessage: String(repeating: "word ", count: 2000), work: nil), .done)?.body
        #expect(long?.count == HostNotice.bodyLimit)
        #expect(long?.hasSuffix("…") == true)
        let address = "https://claude.ai/artifact/" + String(repeating: "u", count: 2000)
        #expect(notice(.turnEnded(lastMessage: "**See** [it](\(address)) now", work: nil), .done)?.body == "See it now")
        let wordless = notice(.turnEnded(lastMessage: "---", work: nil), .done)
        #expect(wordless != nil && wordless?.body == nil)
        let ask = AgentAsk.Draft(verb: .run, subject: .command("make"))
        #expect(notice(.needsUser(activity: "Bash", ask: ask), .needsYou)?.ask == ask)
        #expect(notice(.needsUser(activity: "Bash", ask: ask), .needsYou)?.subject == "agent:p")
    }

    @Test("A turn that failed for the login is the machine's trouble too, and a turn done ends it")
    func login() {
        func outcome(_ kind: AgentEvent.Kind, subagent: String? = nil) -> AgentNotices.Outcome {
            AgentNotices.machineOutcome(
                of: AgentEvent(agent: .claude, paneID: "p", sessionID: "s", subagentID: subagent, kind: kind),
                at: now
            )
        }
        let failed = outcome(
            .turnFailed(error: "authentication_failed", details: nil, lastMessage: nil, work: nil, signedOut: true)
        )
        #expect(failed.posted.map(\.kind) == [.machine])
        #expect(failed.posted.first?.trouble == .agentLogin)
        // The error's words are the adapter's to read: the notices go by what it told.
        let unread = outcome(.turnFailed(error: "authentication_failed", details: nil, lastMessage: nil, work: nil))
        #expect(unread.posted.isEmpty)
        #expect(outcome(.turnEnded(lastMessage: nil, work: nil)).dismissed == [HostNotice.subject(of: .agentLogin)])
        #expect(outcome(.turnEnded(lastMessage: nil, work: BackgroundWork(agents: ["a"]))) == AgentNotices.Outcome())
        #expect(outcome(.turnEnded(lastMessage: nil, work: nil), subagent: "a") == AgentNotices.Outcome())
    }

    @Test("This Mac's host keeps its journal in its data folder as a server's does")
    func journalOnDisk() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "host-notices-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = engine(in: folder)
        let session = "11111111-1111-4111-8111-111111111111"
        _ = await engine.receiveHook(TestHooks.request("UserPromptSubmit", agent: "pane-1", session: session))
        _ = await engine.receiveHook(TestHooks.request("Stop", agent: "pane-1", session: session))
        let book = await engine.notices
        #expect(!book.page(after: nil).notices.isEmpty)
        let file = folder.appending(path: NoticeBook.fileName).path(percentEncoded: false)
        #expect(FileManager.default.fileExists(atPath: file))
    }

    @Test("Hooks post an agent's notice once per status: a second Stop posts nothing, work again takes it back")
    func hooksOnTheEngine() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "host-notices-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = engine(in: folder)
        let session = "11111111-1111-4111-8111-111111111111"
        func hook(_ name: String, _ extra: String = "") async {
            _ = await engine.receiveHook(TestHooks.request(name, agent: "pane-1", session: session, extra))
        }
        await hook("UserPromptSubmit")
        await hook("Stop", #","last_assistant_message":"All done.""#)
        let book = await engine.notices
        let first = book.page(after: nil)
        #expect(first.notices.map(\.kind) == [.done])
        #expect(first.notices.first?.body == "All done.")
        await hook("Stop")
        #expect(book.page(after: nil).position == first.position)
        await hook("UserPromptSubmit")
        #expect(book.page(after: nil).notices.isEmpty)
        await hook("PermissionRequest", #","tool_name":"Bash","tool_input":{"command":"make"}"#)
        #expect(book.page(after: nil).notices.map(\.kind) == [.needsYou])
        await hook("PostToolUse", #","tool_name":"Bash""#)
        #expect(book.page(after: nil).notices.isEmpty)
    }

    private func engine(in folder: URL) -> HostEngine {
        let identity = HostEngine.Identity(hostId: HostID(rawValue: UUID().uuidString), build: "test-build")
        let platform = InProcessHost.systemPlatform
        let storage = HostStorage.inFolder(folder, log: DrakkarLog.silent)
        let adapters = HostAgentAdapters(
            [ClaudeHostAdapter(folders: InProcessHost.noClaude)],
            registry: AgentRegistry([])
        )
        return HostEngine.userMacForTests(
            identity: identity,
            platform: platform,
            storage: storage,
            adapters: adapters
        )
    }
}
