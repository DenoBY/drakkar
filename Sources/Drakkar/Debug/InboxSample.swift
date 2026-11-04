import DrakkarCore
import DrakkarServices
import Foundation

/// Made-up automations and results of the Inbox, for its harness state and its scenario.
enum InboxSample {
    /// The titles the screens look for.
    enum Title {
        static let report = "3 errors in the night logs"
        static let noProject = "2 requests from chats"
        static let question = "Which project is this for?"
        static let failure = "Stopped: no result after 1 hour"
        static let digest = "Top 5 from Reddit"
        static let queued = "Add an index to the invoices table"
        static let archived = "Nothing unusual in the logs"
        static let repositories = "Higher prices on 2 pages"
        static let connectionDeleted = "Can’t run: connection tracker deleted"
    }

    /// The model of the automation with a project, which a session goes on with.
    static let model = "sample-model"

    /// The tool the report's agent asked for and was refused.
    static let refusedTool = "jira.search"
    /// The session of the question and the report.
    static let questionSession = UUID().uuidString.lowercased()
    static let reportSession = UUID().uuidString.lowercased()

    /// The automation with a project.
    static func morningLogs(id: UUID, project: String) -> Automation {
        Automation(id: id, name: "Morning logs", projectPath: project, model: model)
    }

    /// The automation without one.
    static func chatRequests(id: UUID) -> Automation {
        Automation(id: id, name: "Chat requests")
    }

    private static let digest = """
        Five posts people talked about most this week.

        1. [A new way to cache build outputs](https://example.com/news/1): a long thread with benchmarks.
        2. [What broke after the latest OS update](https://example.com/news/2): a list of fixes that work.
        3. [Small teams and on-call](https://example.com/news/3): how people split the nights.
        4. [A faster JSON parser in Rust](https://example.com/news/4): the author answers questions.
        5. [Why we left our monorepo](https://example.com/news/5): the comments disagree.
        """

    /// The results, newest first, of the two automations.
    ///
    /// - Parameters:
    ///   - morning: The automation with a project.
    ///   - chats: The one without.
    ///   - project: Root folder of the first one's project.
    ///   - now: The newest result's moment.
    /// - Returns: The items, the last one in Archive.
    static func items(morning: UUID, chats: UUID, project: String, now: Date) -> [InboxItem] {
        func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
        return [
            InboxItem(
                id: UUID(),
                automationID: chats,
                automationName: "Chat requests",
                sessionID: questionSession,
                createdAt: ago(1),
                title: Title.question,
                body:
                    "Client X asks for a VAT field on the invoice form.\n\nClient X uses both billing and admin-panel.",
                kind: .question(
                    options: [
                        InboxOption(label: "billing", outcome: "Creates a task in its backlog"),
                        InboxOption(label: "admin-panel", outcome: "Creates a task in its backlog"),
                    ],
                    answer: nil
                ),
                durationSeconds: 38,
                tokens: AutomationTokens(input: 1500, output: 400)
            ),
            InboxItem(
                id: UUID(),
                automationID: morning,
                automationName: "Morning logs",
                projectPath: project,
                createdAt: ago(2),
                title: Title.queued,
                kind: .started(InboxStartedTask(title: Title.queued, status: .queued))
            ),
            InboxItem(
                id: UUID(),
                automationID: morning,
                automationName: "Morning logs",
                projectPath: project,
                sessionID: reportSession,
                createdAt: ago(3),
                title: Title.report,
                body: "Three new errors overnight. One of them breaks invoice export for some customers; the other two "
                    + "only add noise.",
                kind: .report(
                    plan: [
                        InboxPlanPoint(
                            title: "Fix the 500 on /invoices/export",
                            detail: "InvoiceExporter reads a missing customer. 41 times since 02:10."
                        ),
                        InboxPlanPoint(
                            title: "Retry the payment webhook after a 429",
                            detail: "The event is dropped on a rate limit. 12 times."
                        ),
                        InboxPlanPoint(
                            title: "Silence the health-check warning",
                            detail: "Logged every minute, nothing is wrong."
                        ),
                    ],
                    startedTasks: []
                ),
                deniedTools: [refusedTool],
                durationSeconds: 192,
                tokens: AutomationTokens(input: 14000, output: 4400)
            ),
            InboxItem(
                id: UUID(),
                automationID: chats,
                automationName: "Chat requests",
                sessionID: UUID().uuidString.lowercased(),
                createdAt: ago(60 * 26),
                title: Title.noProject,
                body: "Two work requests in the chats today. The automation has no project, so choose one for each.",
                kind: .report(
                    plan: [
                        InboxPlanPoint(
                            title: "Add a VAT field to the invoice form",
                            detail: "#billing-dev · Anna",
                            suggestedProject: "billing"
                        ),
                        InboxPlanPoint(
                            title: "Export the user list to CSV",
                            detail: "#support · Mark",
                            suggestedProject: "admin-panel"
                        ),
                    ],
                    startedTasks: []
                ),
                durationSeconds: 52,
                tokens: AutomationTokens(input: 2600, output: 500)
            ),
            InboxItem(
                id: UUID(),
                automationID: morning,
                automationName: "Morning logs",
                projectPath: project,
                runID: UUID(),
                createdAt: ago(60 * 48),
                title: Title.failure,
                kind: .failure(
                    reason: "The time limit stopped this run. It runs again at its next time.",
                    lastOutput: "browser.open  page 39 of 60\nbrowser.open  page 40 of 60"
                ),
                durationSeconds: 3600,
                tokens: AutomationTokens(input: 40000, output: 1200)
            ),
            InboxItem(
                id: UUID(),
                automationID: chats,
                automationName: "Chat requests",
                sessionID: UUID().uuidString.lowercased(),
                createdAt: ago(60 * 50),
                title: Title.digest,
                body: digest,
                kind: .digest,
                durationSeconds: 70,
                tokens: AutomationTokens(input: 4800, output: 400)
            ),
            InboxItem(
                id: UUID(),
                automationID: morning,
                automationName: "Morning logs",
                projectPath: project,
                sessionID: UUID().uuidString.lowercased(),
                createdAt: ago(60 * 72),
                title: Title.repositories,
                body: "Two competitors are cheaper on the Team plan. The plan touches both repositories of shop.",
                kind: .report(
                    plan: [
                        InboxPlanPoint(
                            title: "Lower the Pro plan price",
                            detail: "A competitor now charges less for the same plan.",
                            repositories: ["billing"]
                        ),
                        InboxPlanPoint(
                            title: "Update the pricing page",
                            detail: "It still shows last year's prices.",
                            repositories: ["billing", "admin-panel"]
                        ),
                    ],
                    startedTasks: []
                ),
                durationSeconds: 258,
                tokens: AutomationTokens(input: 24000, output: 3000)
            ),
            InboxItem(
                id: UUID(),
                automationID: chats,
                automationName: "Chat requests",
                createdAt: ago(60 * 73),
                title: Title.connectionDeleted,
                kind: .failure(
                    reason: "Connection tracker was deleted, so its tools are no longer available.",
                    lastOutput: "tracker.create  not available"
                )
            ),
            InboxItem(
                id: UUID(),
                automationID: morning,
                automationName: "Morning logs",
                projectPath: project,
                createdAt: ago(60 * 24 * 9),
                title: Title.archived,
                body: "No new errors overnight.",
                kind: .report(plan: [], startedTasks: []),
                durationSeconds: 160,
                tokens: AutomationTokens(input: 11000, output: 1600),
                isSeen: true,
                archivedAt: ago(60 * 24 * 8)
            ),
        ]
    }
}
