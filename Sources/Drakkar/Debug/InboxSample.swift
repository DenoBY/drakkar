#if DEBUG
import DrakkarModel
import DrakkarServices
import Foundation

/// Made-up automations and results of the Inbox, for its harness state and its scenario.
///
/// What the agents write is in Russian, as a user's agent may write it; what Drakkar writes stays English.
enum InboxSample {
    /// The titles the screens look for; a failed run's is the title its explanation gives it.
    enum Title {
        static let agents = "5 задач для агентов"
        static let problems = "5 проблем в ночных логах"
        static let question = "Для какого проекта эта задача?"
        static let problemsNoProject = "Проблема из чатов"
        static let queued = "Добавить индекс в таблицу invoices"
        static let report = "3 ошибки в ночных логах"
        static let noProject = "2 запроса из чатов"
        static let blocked = "Network blocked before Anthropic’s API (HTTP 403)"
        static let failure = "Stopped: no result after 1 hour"
        static let digest = "Топ-5 с Reddit"
        static let repositories = "Цены выше на 2 страницах"
        static let archived = "Ничего необычного в логах"
    }

    /// The points of ``agentsReport(morning:project:now:)``, by what becomes of them.
    enum AgentPoint {
        static let finishedInMain = "Экспорт падает по таймауту на больших аккаунтах"
        static let closedInMain = "Обновить runbook ночных проверок"
        static let closedInWorkspace = "Повторы вебхуков стоят в одной очереди"
        static let finishedInWorkspace = "PDF счёта теряет подвал"
        static let merged = "Health-check пишет не тем уровнем"
    }

    /// A task an automation asks to start: its card's title and what the workspace's agent is told.
    struct AskedTask {
        let title: String
        let prompt: String
    }

    /// The tasks of the automation with a project that hold its places, in the order they are asked for.
    static let runningTasks = [
        AskedTask(
            title: "Разобрать таймауты экспорта",
            prompt: "Экспорт больших аккаунтов падает по таймауту 30 с. Найди, где он собирает файл в запросе."
        ),
        AskedTask(title: "Обновить runbook", prompt: "В runbook ночных проверок всё ещё прошлогодние проверки."),
        AskedTask(title: "Проверить SSL-сертификаты", prompt: "Проверь, когда истекают сертификаты доменов проекта."),
    ]
    /// The task asked for when all of that automation's places are taken: it waits in the queue.
    static let queuedTask = AskedTask(
        title: Title.queued,
        prompt: "Ночной запрос по `invoices.customer_id` идёт 4 с: таблица читается целиком. Индекс уберёт полный "
            + "проход."
    )

    /// The urgent problem without a group in ``problemsReport(morning:project:now:)``.
    static let urgentProblem = "500 на /invoices/export у клиентов без карты"
    /// The text of the report of problems.
    static let problemsBody =
        "За ночь пять новых проблем. Две бьют по клиентам прямо сейчас: экспорт счетов не "
        + "работает, оплаченные счета висят в `pending`."
    /// The analysis of ``urgentProblem``, in lines and with a fence.
    static let urgentAnalysis = """
        **Где:** `InvoiceExporter.php:88` читает `$invoice->customer->name` без проверки на null. 41 ошибка с 02:10, \
        на 6 аккаунтах.

        ```
        curl -s localhost:8000/invoices/export
        ```
        """

    /// The model of the automation with a project, which a session goes on with.
    static let model = "sample-model"

    /// The tool the report's agent asked for and was refused.
    static let refusedTool = "jira.search"
    /// The session of the question and the report.
    static let questionSession = UUID().uuidString.lowercased()
    static let reportSession = UUID().uuidString.lowercased()

    /// The automation with a project.
    static func morningLogs(id: UUID, project: String, tools: [String] = []) -> Automation {
        Automation(id: id, name: "Утренние логи", projectPath: project, model: model, tools: tools)
    }

    /// The automation without one.
    static func chatRequests(id: UUID) -> Automation {
        Automation(id: id, name: "Запросы из чатов")
    }

    /// The automation of another project, whose run the network refused.
    static func siteCheck(id: UUID, project: String) -> Automation {
        Automation(id: id, name: "Проверка primrose.example", projectPath: project)
    }

    /// The runbook step both reports of the night logs end with, across the two repositories.
    private static let runbook = InboxPlanPoint(
        title: AgentPoint.closedInMain,
        detail: "В нём всё ещё прошлогодние проверки.",
        repositories: ["billing", "admin-panel"]
    )

    /// A report whose points each take an agent: problems of each level but urgent, and the runbook step.
    static func agentsReport(morning: UUID, project: String, now: Date) -> InboxItem {
        InboxItem(
            id: UUID(),
            automationID: morning,
            automationName: "Утренние логи",
            projectPath: project,
            sessionID: UUID().uuidString.lowercased(),
            createdAt: now,
            title: Title.agents,
            body: "Пять дел, которые агент может взять сам.",
            kind: .report(
                plan: [
                    runbook,
                    InboxPlanPoint(
                        title: AgentPoint.finishedInMain,
                        detail: "**Где:** `ExportController@download` собирает файл в запросе. 3 аккаунта за неделю.",
                        severity: .high,
                        tag: "export",
                        summary: "Аккаунты с более чем 10 000 счетов упираются в лимит 30 с.",
                        solution: "Выгружать их в фоне."
                    ),
                    InboxPlanPoint(
                        title: AgentPoint.closedInWorkspace,
                        detail: "**Где:** `webhooks-retry` — одна очередь на всех; задержка доходит до 40 минут.",
                        severity: .normal,
                        tag: "webhook",
                        summary: "Один медленный клиент задерживает повторы всех остальных.",
                        solution: "Дать каждому клиенту свою очередь."
                    ),
                    InboxPlanPoint(
                        title: AgentPoint.finishedInWorkspace,
                        detail: "**Где:** шаблон `invoice.blade.php`, подвал не помещается, когда строк больше 28.",
                        severity: .normal,
                        tag: "export",
                        summary: "На последней странице подвал пропадает.",
                        solution: "Зарезервировать под него высоту."
                    ),
                    InboxPlanPoint(
                        title: AgentPoint.merged,
                        detail: "**Где:** `HealthCheck.php:31`.",
                        severity: .normal,
                        tag: "logs",
                        summary: "Нормальный ответ пишется как `warning`.",
                        solution: "Понизить запись до `debug`."
                    ),
                ],
                startedTasks: []
            ),
            durationSeconds: 185,
            tokens: AutomationTokens(input: 18000, output: 4000)
        )
    }

    /// A report of problems of all three levels, in two groups and none, out of their order, with the runbook step.
    static func problemsReport(morning: UUID, project: String, now: Date) -> InboxItem {
        InboxItem(
            id: UUID(),
            automationID: morning,
            automationName: "Утренние логи",
            projectPath: project,
            sessionID: UUID().uuidString.lowercased(),
            createdAt: now.addingTimeInterval(-1),
            title: Title.problems,
            body: problemsBody,
            kind: .report(
                plan: [
                    runbook,
                    InboxPlanPoint(
                        title: "Курс валют запрашивается на каждый счёт",
                        detail: "**Где:** `CurrencyRates::rateFor()` ходит в сервис на каждый вызов; кеша нет. "
                            + "Выгрузка идёт 9 минут, из них 7 — ожидание ответа.",
                        group: "Платежи",
                        severity: .high,
                        tag: "rates",
                        summary: "Ночная выгрузка делает 2 400 одинаковых запросов к сервису курсов.",
                        solution: "Кешировать курс на сутки."
                    ),
                    InboxPlanPoint(
                        title: "Вебхук оплаты теряет событие после 429",
                        detail: "**Где:** `PaymentWebhookController.php:54` отвечает `200` и не сохраняет событие, "
                            + "когда платёжный сервис вернул `429`. 12 раз за ночь.",
                        group: "Платежи",
                        severity: .urgent,
                        tag: "webhook",
                        summary: "После `429` событие выбрасывается без повтора. **Оплаченные счета** остаются "
                            + "`pending`.",
                        solution: "Сохранять событие и повторять с растущей паузой."
                    ),
                    InboxPlanPoint(
                        title: "CSV теряет ведущие нули номера счёта",
                        detail: "**Где:** `CsvWriter` пишет номер числом. Excel и импорт бухгалтерии отбрасывают нули.",
                        group: "Экспорт",
                        severity: .high,
                        tag: "export",
                        summary: "Номера вида `00412` приходят как `412`, бухгалтерия не находит счета.",
                        solution: "Писать номер как текст."
                    ),
                    InboxPlanPoint(
                        title: urgentProblem,
                        detail: urgentAnalysis,
                        severity: .urgent,
                        tag: "export",
                        summary: "`InvoiceExporter` читает удалённого клиента. **Экспорт счетов не работает** у всех "
                            + "с удалённым клиентом.",
                        solution: "Пропускать счета без клиента и перечислять их в конце выгрузки."
                    ),
                    InboxPlanPoint(
                        title: "Предупреждение health-check засоряет лог",
                        detail: "**Где:** `HealthCheck.php:31`, 1 440 записей за сутки — по одной в минуту.",
                        group: "Экспорт",
                        tag: "logs",
                        summary: "Проверка пишет `warning` на нормальный ответ. Вреда нет, только шум.",
                        solution: "Понизить запись до `debug`."
                    ),
                ],
                startedTasks: []
            ),
            durationSeconds: 278,
            tokens: AutomationTokens(input: 26000, output: 5000)
        )
    }

    /// A problem in a report with no project, whose buttons ask for one.
    static func problemNoProject(chats: UUID, now: Date) -> InboxItem {
        InboxItem(
            id: UUID(),
            automationID: chats,
            automationName: "Запросы из чатов",
            sessionID: UUID().uuidString.lowercased(),
            createdAt: now.addingTimeInterval(-61),
            title: Title.problemsNoProject,
            body: "Одна просьба в чатах за сегодня.",
            kind: .report(
                plan: [
                    InboxPlanPoint(
                        title: "В форме счёта нет поля VAT",
                        detail: "**Откуда:** `#billing-dev`, Анна, 11:20. Поле нужно в форме и в PDF счёта.",
                        suggestedProject: "billing",
                        summary: "Клиент X не может ввести свой номер VAT.",
                        solution: "Добавить поле."
                    )
                ],
                startedTasks: []
            ),
            durationSeconds: 41,
            tokens: AutomationTokens(input: 1900, output: 400)
        )
    }

    /// The session of the run the network refused, in its output too.
    private static let blockedSession = "6f1c2a40-3d7e-4b8a-9c51-2e0f7a9d4b13"
    /// What the agent of a run refused at the network's edge printed, as `claude` writes its stream: the session's
    /// start, the API's error and the result.
    static let blockedOutput =
        [
            [
                #"{"type":"system","subtype":"init","#,
                #""cwd":"/Users/you/Library/Application Support/Drakkar/automations/proverka-primrose-example","#,
                #""session_id":"\#(blockedSession)","#,
                #""tools":["Edit","Glob","Grep","Read","Skill","Write","mcp__drakkar__inbox_ask","#,
                #""mcp__drakkar__inbox_report","mcp__primrose-prod__exec"],"#,
                #""mcp_servers":[{"name":"drakkar","status":"connected","source":"dynamic"},"#,
                #"{"name":"primrose-prod","status":"connected","source":"dynamic"}],"#,
                #""model":"claude-opus","permissionMode":"dontAsk","apiKeySource":"none","#,
                #""claude_code_version":"2.1.319","output_style":"default","#,
                #""uuid":"0b5d7e21-94c3-4f6a-8e12-7c3a9f0d5e64","#,
                #""original_cwd":"/Users/you/Library/Application Support/Drakkar/automations/proverka-primrose-example","#,
                #""additional_directories":["/Users/you/Projects/Primrose"]}"#,
            ],
            [
                #"{"type":"assistant","message":{"diagnostics":null,"id":"2d8e4f6a-1b3c-4d5e-8f70-a1b2c3d4e5f6","#,
                #""container":null,"model":"<synthetic>","role":"assistant","stop_details":null,"#,
                #""stop_reason":"stop_sequence","stop_sequence":"","type":"message","usage":{"output_tokens_details":null,"#,
                #""input_tokens":0,"output_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"#,
                #""server_tool_use":{"web_search_requests":0,"web_fetch_requests":0},"service_tier":null,"#,
                #""cache_creation":{"ephemeral_1h_input_tokens":0,"ephemeral_5m_input_tokens":0},"inference_geo":null,"#,
                #""iterations":null,"speed":null,"fallback_credit":null},"content":[{"type":"text","text":"#,
                #""\#(blockedReason)"}],"context_management":null},"parent_tool_use_id":null,"#,
                #""session_id":"\#(blockedSession)","uuid":"5e7f9a1b-2c4d-4e6f-9a8b-c0d1e2f3a4b5","#,
                #""timestamp":"2026-11-06T09:42:58.032Z","error":"invalid_request","is_api_error_message":true,"#,
                #""api_error_status":403,"api_error":"network_edge_blocked","api_error_origin":"first_party"}"#,
            ],
            [
                #"{"duration_api_ms":0,"stop_reason":"stop_sequence","session_id":"\#(blockedSession)","#,
                #""total_cost_usd":0,"usage":{"output_tokens_details":{"thinking_tokens":0},"input_tokens":0,"#,
                #""cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":0,"#,
                #""server_tool_use":{"web_search_requests":0,"web_fetch_requests":0},"service_tier":"standard","#,
                #""cache_creation":{"ephemeral_1h_input_tokens":0,"ephemeral_5m_input_tokens":0},"inference_geo":"","#,
                #""iterations":[],"speed":"standard","fallback_credit":null},"modelUsage":{},"permission_denials":[],"#,
                #""terminal_reason":"api_error","fast_mode_state":"off","#,
                #""fast_mode_disabled_reason":"sdk_opt_in_required","subagent_stats":{"spawned":0,"#,
                #""requested":{"background":0,"foreground":0,"unset":0},"started_in_background":0,"max_depth":0,"#,
                #""spawned_by_subagents":0,"completed":0,"failed":0,"killed":{"parent":0,"user":0,"system":0},"#,
                #""refused":{"depth_limit":0,"concurrency_limit":0,"budget":0},"by_type":{}},"safety_stops":0,"#,
                #""is_error":true,"num_turns":1,"subtype":"success","api_error_status":403,"#,
                #""api_error_origin":"first_party","api_error":"network_edge_blocked","#,
                #""result":"\#(blockedReason)","type":"result","duration_ms":363,"#,
                #""uuid":"8c9d0e1f-2a3b-4c5d-8e6f-7a8b9c0d1e2f","queued_turn_count":0,"result_index":0,"#,
                #""model_usage_since_last_result":{},"credential_expires_at":"2026-12-01T22:09:03.385Z"}"#,
            ],
        ].map { $0.joined() }.joined(separator: "\n") + "\n"

    /// The text of the error the API gave the run the network refused, the failure's reason.
    private static let blockedReason =
        "API Error: Request blocked before it reached Anthropic's API (HTTP 403) · the "
        + "network this request came from isn't allowed: usually an unsupported region, or a VPN, proxy or hosting "
        + "network · signing in again won't change this · check your VPN or network and retry · supported regions: "
        + "https://anthropic.com/supported-countries"

    /// A run the network refused before the API, as Drakkar records it: the agent's code of the error and the end of
    /// its output, from the day before.
    static func blockedRun(check: UUID, project: String, now: Date) -> InboxItem {
        InboxItem(
            id: UUID(),
            automationID: check,
            automationName: "Проверка primrose.example",
            projectPath: project,
            runID: UUID(),
            sessionID: blockedSession,
            createdAt: now.addingTimeInterval(-(26 * 60 + 23) * 60),
            title: "Run failed",
            kind: .failure(reason: blockedReason, lastOutput: blockedOutput, errorCode: "network_edge_blocked"),
            durationSeconds: 55,
            tokens: AutomationTokens(input: 0, output: 0)
        )
    }

    private static let digest = """
        Пять постов, которые больше всего обсуждали на этой неделе.

        1. [Новый способ кешировать результаты сборки](https://example.com/news/1): длинная ветка с замерами.
        2. [Что сломалось после последнего обновления ОС](https://example.com/news/2): список рабочих исправлений.
        3. [Маленькие команды и дежурства](https://example.com/news/3): как делят ночи.
        4. [Быстрый парсер JSON на Rust](https://example.com/news/4): автор отвечает на вопросы.
        5. [Почему мы ушли из монорепозитория](https://example.com/news/5): в комментариях спорят.
        """

    /// The results, newest first, of the automations with a project and without, that the background program
    /// leaves.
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
                automationName: "Запросы из чатов",
                sessionID: questionSession,
                createdAt: ago(1),
                title: Title.question,
                body: "Клиент X просит поле VAT в форме счёта. Клиент X пользуется и billing, и admin-panel.",
                kind: .question(
                    options: [
                        InboxOption(label: "billing", outcome: "Создаст задачу в его бэклоге"),
                        InboxOption(label: "admin-panel", outcome: "Создаст задачу в его бэклоге"),
                    ],
                    answer: nil
                ),
                durationSeconds: 38,
                tokens: AutomationTokens(input: 1500, output: 400)
            ),
            InboxItem(
                id: UUID(),
                automationID: morning,
                automationName: "Утренние логи",
                projectPath: project,
                sessionID: reportSession,
                createdAt: ago(3),
                title: Title.report,
                body: "Три новые ошибки за ночь. Одна ломает экспорт счетов у части клиентов, две другие только шумят.",
                kind: .report(
                    plan: [
                        InboxPlanPoint(
                            title: "Исправить 500 на /invoices/export",
                            detail: "`InvoiceExporter` читает удалённого клиента. 41 раз с 02:10."
                        ),
                        InboxPlanPoint(
                            title: "Повторять вебхук оплаты после 429",
                            detail: "Событие выбрасывается при лимите. 12 раз."
                        ),
                        InboxPlanPoint(
                            title: "Убрать предупреждение health-check",
                            detail: "Пишется каждую минуту, хотя всё в порядке."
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
                automationName: "Запросы из чатов",
                sessionID: UUID().uuidString.lowercased(),
                createdAt: ago(60 * 26),
                title: Title.noProject,
                body: "Две просьбы о работе в чатах за сегодня. У автоматизации нет проекта — выберите проект для "
                    + "каждой.",
                kind: .report(
                    plan: [
                        InboxPlanPoint(
                            title: "Добавить поле VAT в форму счёта",
                            detail: "#billing-dev · Анна",
                            suggestedProject: "billing"
                        ),
                        InboxPlanPoint(
                            title: "Выгрузка списка пользователей в CSV",
                            detail: "#support · Марк",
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
                automationName: "Утренние логи",
                projectPath: project,
                runID: UUID(),
                sessionID: UUID().uuidString.lowercased(),
                createdAt: ago(60 * 48),
                title: "Run failed",
                kind: .failure(
                    reason: "Stopped after 1 hour, the limit of a run.",
                    lastOutput: "browser.open  page 39 of 60\nbrowser.open  page 40 of 60",
                    errorCode: RunFailureCode.timeout
                ),
                durationSeconds: 3600
            ),
            InboxItem(
                id: UUID(),
                automationID: chats,
                automationName: "Запросы из чатов",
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
                automationName: "Утренние логи",
                projectPath: project,
                sessionID: UUID().uuidString.lowercased(),
                createdAt: ago(60 * 72),
                title: Title.repositories,
                body: "Два конкурента дешевле на тарифе Team. План затрагивает оба репозитория.",
                kind: .report(
                    plan: [
                        InboxPlanPoint(
                            title: "Снизить цену тарифа Pro",
                            detail: "Конкурент теперь берёт меньше за тот же тариф.",
                            repositories: ["billing"]
                        ),
                        InboxPlanPoint(
                            title: "Обновить страницу цен",
                            detail: "На ней всё ещё прошлогодние цены.",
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
                automationID: morning,
                automationName: "Утренние логи",
                projectPath: project,
                sessionID: UUID().uuidString.lowercased(),
                createdAt: ago(60 * 24 * 9),
                title: Title.archived,
                body: "За ночь новых ошибок нет.",
                kind: .report(plan: [], startedTasks: []),
                durationSeconds: 160,
                tokens: AutomationTokens(input: 11000, output: 1600),
                isSeen: true,
                archivedAt: ago(60 * 24 * 8)
            ),
        ]
    }
}
#endif
