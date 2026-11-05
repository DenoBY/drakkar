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
        static let problems = "5 problems in the night logs"
        static let problemsNoProject = "A problem from the chats"
        static let agents = "5 things for agents"
    }

    /// The points of ``agentsReport(morning:project:now:)``, by what becomes of them.
    enum AgentPoint {
        static let finishedInMain = "Export times out on large accounts"
        static let closedInMain = "Update the runbook of the health checks"
        static let closedInWorkspace = "Webhook retries share one queue"
        static let finishedInWorkspace = "Invoice PDF loses its footer"
        static let merged = "Health check logs at the wrong level"
    }

    /// The urgent problem listed first in ``problemsReport(morning:project:now:)``.
    static let urgentProblem = "500 on /invoices/export for customers with no card"
    /// The text of the report, in lines and with an indent, as an agent writes one: 2 breaks and no code.
    static let problemsBody = """
        Five new problems overnight.
        Two of them hurt customers right now:

            invoice export is down,
            and paid invoices stay pending.
        """
    /// The analysis of ``urgentProblem``, in lines and with a fence.
    static let urgentAnalysis = """
        **Where:** `InvoiceExporter.php:88` reads `$invoice->customer->name` with no check for null.
        41 errors since 02:10, on 6 accounts.

        ```
        curl -s localhost:8000/invoices/export
        ```

        Check that export no longer fails on the account `acme-eu`.
        """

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

    /// A report whose plan is problems, a plain step among them; `body` keeps the lines of an agent's text.
    static func problemsReport(morning: UUID, project: String, now: Date) -> InboxItem {
        InboxItem(
            id: UUID(),
            automationID: morning,
            automationName: "Morning logs",
            projectPath: project,
            sessionID: UUID().uuidString.lowercased(),
            createdAt: now,
            title: Title.problems,
            body: problemsBody,
            kind: .report(
                plan: [
                    InboxPlanPoint(
                        title: "Update the runbook of the night checks",
                        detail: "What to do on new errors."
                    ),
                    InboxPlanPoint(
                        title: "Currency rate asked for on every invoice",
                        detail: "`InvoiceTotals::convert()`. The limit of the plan is 3,000 a day.",
                        group: "Payments",
                        severity: .normal,
                        tag: "rates",
                        summary: "The night export makes 2,400 identical requests to the rates service.",
                        solution: "Cache the rate for a day."
                    ),
                    InboxPlanPoint(
                        title: "The payment webhook loses an event after a 429",
                        detail: "`PaymentWebhookController.handle()` only writes the rate limit to its log.",
                        group: "Payments",
                        severity: .urgent,
                        tag: "webhook",
                        summary: "After a `429` the event is dropped with no retry. **Paid invoices** stay `pending`.",
                        solution: "Keep the event and retry with a growing pause."
                    ),
                    InboxPlanPoint(
                        title: "CSV loses the leading zeros of an invoice number",
                        detail: "`CsvExporter::row()` turns the number into a number.",
                        group: "Export",
                        severity: .normal,
                        tag: "export",
                        summary: "Numbers such as `00412` arrive as `412`, and accounting can't find the invoices.",
                        solution: "Write the number as text."
                    ),
                    InboxPlanPoint(
                        title: urgentProblem,
                        detail: urgentAnalysis,
                        severity: .urgent,
                        tag: "export",
                        summary: "`InvoiceExporter` reads a customer that is gone. **Invoice export is down** for "
                            + "everyone with a deleted customer.",
                        solution: "Skip invoices with no customer and list them at the end of the export."
                    ),
                    InboxPlanPoint(
                        title: "Health-check warning fills the log",
                        group: "Export",
                        summary: "The check writes a `warning` on a normal answer. No harm, only noise.",
                        solution: "Lower the entry to `debug`."
                    ),
                ],
                startedTasks: []
            ),
            durationSeconds: 278,
            tokens: AutomationTokens(input: 26000, output: 5200)
        )
    }

    /// A report whose points each take an agent, a plain step with its repositories among the problems.
    static func agentsReport(morning: UUID, project: String, now: Date) -> InboxItem {
        InboxItem(
            id: UUID(),
            automationID: morning,
            automationName: "Morning logs",
            projectPath: project,
            sessionID: UUID().uuidString.lowercased(),
            createdAt: now,
            title: Title.agents,
            body: "Five things an agent can take on.",
            kind: .report(
                plan: [
                    InboxPlanPoint(
                        title: AgentPoint.closedInMain,
                        detail: "It still names last year's checks.",
                        repositories: ["billing", "admin-panel"]
                    ),
                    InboxPlanPoint(
                        title: AgentPoint.finishedInMain,
                        severity: .normal,
                        tag: "export",
                        summary: "Accounts with over 10,000 invoices hit the 30 s limit.",
                        solution: "Export them in the background."
                    ),
                    InboxPlanPoint(
                        title: AgentPoint.closedInWorkspace,
                        severity: .normal,
                        tag: "webhook",
                        summary: "One slow customer holds up everyone's retries.",
                        solution: "Give each customer a queue."
                    ),
                    InboxPlanPoint(
                        title: AgentPoint.finishedInWorkspace,
                        severity: .normal,
                        tag: "export",
                        summary: "The footer goes missing on the last page.",
                        solution: "Reserve its height."
                    ),
                    InboxPlanPoint(
                        title: AgentPoint.merged,
                        severity: .normal,
                        tag: "logs",
                        summary: "A normal answer is written as a `warning`.",
                        solution: "Lower the entry to `debug`."
                    ),
                ],
                startedTasks: []
            )
        )
    }

    /// A problem in a report with no project, whose buttons ask for one.
    static func problemNoProject(chats: UUID, now: Date) -> InboxItem {
        InboxItem(
            id: UUID(),
            automationID: chats,
            automationName: "Chat requests",
            sessionID: UUID().uuidString.lowercased(),
            createdAt: now.addingTimeInterval(-60),
            title: Title.problemsNoProject,
            body: "One request in the chats today.",
            kind: .report(
                plan: [
                    InboxPlanPoint(
                        title: "VAT field is missing on the invoice form",
                        detail: "#billing-dev · Anna",
                        suggestedProject: "billing",
                        summary: "Client X can't enter its VAT number.",
                        solution: "Add the field."
                    )
                ],
                startedTasks: []
            )
        )
    }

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
