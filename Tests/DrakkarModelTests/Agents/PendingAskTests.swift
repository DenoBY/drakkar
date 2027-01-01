import Foundation
import Testing

@testable import DrakkarModel

struct PendingAskTests {
    private static func ask(
        _ content: PendingAsk.Content,
        offers: [PendingAskAnswer.Kind] = [.allow, .deny],
        subagent: String? = nil
    ) -> PendingAsk {
        PendingAsk(
            agent: .claude,
            seat: AgentSeat(pane: "p", session: "s"),
            subagentID: subagent,
            receivedAt: Date(timeIntervalSince1970: 1_700_000_000),
            content: content,
            offers: offers
        )
    }

    private static func command(_ text: String) -> PendingAsk {
        ask(.permission(PendingAsk.Permission(tool: "Bash", subject: .command(PendingAsk.Text(text)))))
    }

    private static func edit(_ path: String, lines: Int = 1) -> FileEdit {
        let added = (1...lines).map { DiffLine(kind: .added, text: "line \($0)", oldNumber: nil, newNumber: $0) }
        let hunk = Hunk(oldStart: 0, oldCount: 0, newStart: 1, newCount: lines, header: "", lines: added)
        return FileEdit(id: path, path: path, hunks: [hunk], additions: lines, deletions: 0)
    }

    private static func edits(_ files: [FileEdit]) -> PendingAsk {
        ask(.permission(PendingAsk.Permission(tool: "Edit", subject: .edits(PendingAsk.Edits(files)))))
    }

    private static let questions = [
        PendingAsk.Question(
            header: "Search",
            text: "Which search?",
            options: [PendingAsk.Option(title: "Pagefind", explanation: "40 KB"), PendingAsk.Option(title: "Algolia")],
            takesOwnText: true
        ),
        PendingAsk.Question(
            text: "Which pages?",
            options: [PendingAsk.Option(title: "Guides"), PendingAsk.Option(title: "Blog")],
            takesSeveral: true
        ),
    ]

    private static let whole: [PendingAsk] = [
        ask(
            .permission(
                PendingAsk.Permission(
                    tool: "Bash",
                    purpose: "Run the tests",
                    subject: .command(PendingAsk.Text("swift test")),
                    suggestions: [
                        PendingAsk.Suggestion(id: "0", title: "Allow", items: ["swift *"], scope: "For this session")
                    ]
                )
            )
        ),
        edits([edit("/p/a.swift"), edit("/p/b.swift", lines: 3)]),
        ask(.permission(PendingAsk.Permission(tool: "WebFetch", subject: .text(PendingAsk.Text("example.com"))))),
        ask(.questions(questions), offers: [.replies]),
        ask(.plan(PendingAsk.Text("1. Do it\n2. Test it")), offers: [.startPlan, .changePlan]),
    ]

    @Test(arguments: whole)
    func shortAskIsListedWholeAndReadsBack(_ ask: PendingAsk) throws {
        #expect(ask.listed() == ask)
        #expect(try JSONDecoder().decode(PendingAsk.self, from: JSONEncoder().encode(ask)) == ask)
    }

    @Test func unknownKindsReadAndAreNotToBeApproved() throws {
        let known = try JSONValue(encoding: Self.command("ls"))
        var newContent = try #require(known.objectValue)
        newContent["content"] = ["kind": "payment", "payment": ["sum": 3]]
        newContent["offers"] = ["allow", "deny", "postpone"]
        let content = try JSONValue.object(newContent).decode(PendingAsk.self)
        #expect(content.content == .unknown(kind: "payment"))
        #expect(content.shownOffers.map(\.rawValue) == ["deny", "postpone"])

        var newSubject = try #require(known.objectValue)
        newSubject["content"] = [
            "kind": "permission",
            "permission": ["tool": "Paint", "subject": ["kind": "picture"], "suggestions": []],
        ]
        let subject = try JSONValue.object(newSubject).decode(PendingAsk.self)
        #expect(
            subject.content == .permission(PendingAsk.Permission(tool: "Paint", subject: .unknown(kind: "picture")))
        )
        #expect(subject.shownOffers == [.deny])
        #expect(Self.command("ls").shownOffers == [.allow, .deny])
    }

    @Test(arguments: [
        ("many lines", String(repeating: "echo\n", count: 5000), 5000),
        ("one long line", String(repeating: "x", count: 100_000), 1),
        ("one long character", "e" + String(repeating: "\u{301}", count: 100_000), 1),
    ])
    func longCommandIsCutAndTellsHowLongItIs(_ name: String, text: String, lines: Int) throws {
        let listed = Self.command(text).listed()
        guard case .permission(let permission) = listed.content, case .command(let command) = permission.subject else {
            Issue.record("another content: \(listed.content)")
            return
        }
        #expect(listed.isCut)
        #expect(command.lineCount == lines)
        #expect(!command.text.isEmpty && text.unicodeScalars.starts(with: command.text.unicodeScalars))
        #expect(EditPatch.lineCount(of: command.text) <= ToolOutput.maxLines)
        #expect(command.text.unicodeScalars.count <= ToolOutput.maxCharacters)
    }

    @Test(arguments: [
        edits([edit("/p/a.swift", lines: 5000)]),
        edits((1...5000).map { edit("/p/\($0).swift") }),
        ask(.questions((1...5000).map { PendingAsk.Question(text: "\($0)?", options: []) })),
        ask(
            .questions([PendingAsk.Question(text: "?", options: (1...5000).map { PendingAsk.Option(title: "\($0)") })])
        ),
        ask(.plan(PendingAsk.Text(String(repeating: "step\n", count: 5000)))),
        ask(
            .permission(
                PendingAsk.Permission(
                    tool: "Bash",
                    subject: .command(PendingAsk.Text("ls")),
                    suggestions: [PendingAsk.Suggestion(id: "0", title: "All", items: (1...5000).map { "ls \($0)" })]
                )
            )
        ),
    ])
    func everythingInAnAskSharesTheLimits(_ ask: PendingAsk) throws {
        let listed = ask.listed()
        #expect(listed.isCut)
        #expect(try JSONEncoder().encode(listed).count < 64 * 1024)
        #expect(listed.title == ask.title)
        let halved = try #require(PendingAsk.ListLimits().halved)
        #expect(try JSONEncoder().encode(ask.listed(within: halved)).count < JSONEncoder().encode(listed).count)
    }

    @Test func takesOnlyWhatItOffersAndWhatFits() {
        let suggestion = PendingAsk.Suggestion(id: "0", title: "Allow all edits")
        let permission = Self.ask(
            .permission(
                PendingAsk.Permission(
                    tool: "Bash",
                    subject: .command(PendingAsk.Text("ls")),
                    suggestions: [suggestion]
                )
            ),
            offers: [.allow, .allowSuggested, .deny]
        )
        #expect(permission.takes(.allow) && permission.takes(.deny) && permission.takes(.allowSuggested(id: "0")))
        #expect(!permission.takes(.allowSuggested(id: "1")))
        #expect(!permission.takes(.denySaying("Use make")))
        #expect(!permission.takes(.startPlan(mode: nil)))

        let plan = Self.ask(.plan(PendingAsk.Text("1. Do it")), offers: [.startPlan, .changePlan])
        #expect(plan.takes(.startPlan(mode: .manual)) && plan.takes(.changePlan("Test first")))
        #expect(!plan.takes(.changePlan(" \n")) && !plan.takes(.allow))
    }

    @Test(
        arguments: [
            ([.init(options: [0]), .init(options: [1, 0])], true),
            ([.init(text: "ripgrep"), .init(options: [1])], true),
            ([.init(options: [0])], false),
            ([.init(options: [0, 1]), .init(options: [1])], false),
            ([.init(options: [0], text: "ripgrep"), .init(options: [1])], false),
            ([.init(options: [0]), .init(text: "all")], false),
            ([.init(options: [0]), .init()], false),
            ([.init(options: [2]), .init(options: [1])], false),
            ([.init(options: [0]), .init(options: [1, 1])], false),
        ] as [([PendingAskAnswer.Reply], Bool)]
    )
    func repliesFitTheQuestions(_ replies: [PendingAskAnswer.Reply], fits: Bool) {
        #expect(Self.ask(.questions(Self.questions), offers: [.replies]).takes(.replies(replies)) == fits)
    }

    @Test(arguments: [
        (command("ls"), "Claude wants to run a command", "Run a command?"),
        (edits([edit("/p/Cart.php")]), "Claude wants to edit a file", "Edit Cart.php?"),
        (edits([edit("/p/a"), edit("/p/b")]), "Claude wants to edit 2 files", "Edit 2 files?"),
        (whole[2], "Claude wants to use WebFetch", "Use WebFetch?"),
        (ask(.questions([questions[0]])), "Claude has a question", "Claude asks"),
        (ask(.questions(questions)), "Claude has a question", "Claude asks"),
        (whole[4], "Claude has a plan", "Start on this plan?"),
        (ask(.unknown(kind: "payment")), "Claude needs you", "Claude needs you"),
        (
            ask(.permission(.init(tool: "Bash", subject: .command(.init("ls")))), subagent: "a1"),
            "Claude’s subagent wants to run a command", "Run a command?"
        ),
    ])
    func words(_ ask: PendingAsk, title: String, question: String) {
        #expect(ask.title == title)
        #expect(ask.question == question)
    }
}
