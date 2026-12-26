#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension Automation {
    /// Reads `automation.json`.
    ///
    /// A file written by hand or by an agent can hold anything, so every field is checked here and a
    /// bad one gives a reason instead of a default: an unknown key is more likely a typo than a choice.
    ///
    /// `secret_from` of a file from before secrets were turned on in tools reads as `secret(<connection>)` among its
    /// tools: the file and its Allow stay as they are until the next save writes it so.
    ///
    /// - Throws: `AutomationFileError` with the reason.
    package static func parse(_ data: Data) throws(AutomationFileError) -> Automation {
        var fields = try AutomationFields(data: data)
        let id = try fields.uuid("id")
        let name = try fields.name("name")
        let projectPath = try fields.absolutePath("project")
        let schedule = try fields.schedule("when")
        let missedWithinHours = try fields.positiveInt("missed_within_hours")
        let runFirst = try fields.script("run_first")
        let runAfter = try fields.script("run_after")
        let secretFrom = try fields.text("secret_from")
        let showInInbox = try fields.inboxRule("show_in_inbox")
        let agent = try fields.agent("agent")
        let model = try fields.model("model")
        var tools = try fields.tools("tools")
        if let secretFrom, !tools.contains(AutomationToolName.secret(secretFrom).name) {
            tools.append(AutomationToolName.secret(secretFrom).name)
        }
        let tasksAtOnce = try fields.tasksAtOnce("tasks_at_once")
        try fields.rejectUnknownKeys()
        return Automation(
            id: id,
            name: name,
            projectPath: projectPath,
            schedule: schedule,
            missedWithinHours: missedWithinHours ?? defaultMissedWithinHours,
            runFirst: runFirst,
            runAfter: runAfter,
            showInInbox: showInInbox,
            agent: agent,
            model: model,
            tools: tools,
            tasksAtOnce: tasksAtOnce ?? defaultTasksAtOnce
        )
    }

    /// Writes `automation.json`, with sorted keys so that the same settings give the same bytes for Allow.
    ///
    /// `tasks_at_once` is written only when it is not the default, so a file from before it keeps its bytes.
    ///
    /// - Throws: `EncodingError` from `JSONEncoder`.
    package func encoded() throws -> Data {
        var object: [String: JSONValue] = [
            "id": .string(id.uuidString.lowercased()),
            "name": .string(name),
            "when": schedule.fileValue,
            "missed_within_hours": .number(Double(missedWithinHours)),
            "show_in_inbox": .string(showInInbox.rawValue),
            "agent": .string(agent.rawValue),
            "tools": .array(tools.map(JSONValue.string)),
        ]
        object["project"] = projectPath.map(JSONValue.string)
        object["run_first"] = runFirst.map(JSONValue.string)
        object["run_after"] = runAfter.map(JSONValue.string)
        object["model"] = model.map(JSONValue.string)
        if tasksAtOnce != Self.defaultTasksAtOnce { object["tasks_at_once"] = .number(Double(tasksAtOnce)) }
        return try AutomationJSON.encode(JSONValue.object(object))
    }
}

extension AutomationSchedule {
    fileprivate var fileValue: JSONValue {
        switch self {
        case .manual: .object(["kind": .string("manual")])
        case .everyTenMinutes: .object(["kind": .string("10min")])
        case .everyHour: .object(["kind": .string("hour")])
        case .daily(let time): .object(["kind": .string("day"), "time": .string(time.text)])
        case .weekdays(let time): .object(["kind": .string("weekdays"), "time": .string(time.text)])
        case .mondays(let time): .object(["kind": .string("mondays"), "time": .string(time.text)])
        case .custom(let cron): .object(["kind": .string("custom"), "cron": .string(cron.text)])
        }
    }
}

/// The members of a JSON object, read one by one, remembering which were asked for.
private struct AutomationFields {
    private static let maxMissedHours = 87_600

    private let object: [String: JSONValue]
    private let prefix: String
    private var read: Set<String> = []

    init(data: Data) throws(AutomationFileError) {
        let value = try AutomationJSON.decode(JSONValue.self, from: data, file: Automation.fileName)
        guard case .object(let object) = value else { throw Self.error(.notObject) }
        self.object = object
        self.prefix = ""
    }

    private init(object: [String: JSONValue], prefix: String) {
        self.object = object
        self.prefix = prefix
    }

    private static func error(_ problem: AutomationFileError.Problem) -> AutomationFileError {
        AutomationFileError(file: Automation.fileName, problem: problem)
    }

    private func invalid(_ key: String, _ reason: String) -> AutomationFileError {
        Self.error(.invalidValue(key: prefix + key, reason: reason))
    }

    private mutating func value(_ key: String) -> JSONValue? {
        read.insert(key)
        guard let value = object[key], value != .null else { return nil }
        return value
    }

    /// The text of `key`, `nil` when it is absent.
    mutating func text(_ key: String) throws(AutomationFileError) -> String? {
        guard let value = value(key) else { return nil }
        guard case .string(let text) = value else { throw invalid(key, "must be text") }
        return text
    }

    private mutating func requiredText(_ key: String) throws(AutomationFileError) -> String {
        guard let text = try text(key) else { throw Self.error(.missingKey(prefix + key)) }
        return text
    }

    mutating func uuid(_ key: String) throws(AutomationFileError) -> UUID {
        guard let id = UUID(uuidString: try requiredText(key)) else { throw invalid(key, "must be a UUID") }
        return id
    }

    mutating func name(_ key: String) throws(AutomationFileError) -> String {
        let name = try requiredText(key).trimming(.whitespacesAndNewlines)
        guard !name.isEmpty else { throw invalid(key, "must not be empty") }
        return name
    }

    mutating func absolutePath(_ key: String) throws(AutomationFileError) -> String? {
        guard let path = try text(key) else { return nil }
        guard path.hasPrefix("/") else { throw invalid(key, "must be the full path of one project's folder") }
        return path
    }

    mutating func positiveInt(_ key: String) throws(AutomationFileError) -> Int? {
        guard let value = value(key) else { return nil }
        // `Int(exactly:)`: a huge or fractional number in the file must give a reason, not a trap.
        guard case .number(let number) = value, let hours = Int(exactly: number),
            (1...Self.maxMissedHours).contains(hours)
        else {
            throw invalid(key, "must be a whole number of hours, from 1 to \(Self.maxMissedHours)")
        }
        return hours
    }

    mutating func tasksAtOnce(_ key: String) throws(AutomationFileError) -> Int? {
        guard let value = value(key) else { return nil }
        let range = Automation.tasksAtOnceRange
        guard case .number(let number) = value, let count = Int(exactly: number), range.contains(count) else {
            throw invalid(
                key,
                "must be how many tasks run at once, a whole number from \(range.lowerBound) to \(range.upperBound)"
            )
        }
        return count
    }

    mutating func script(_ key: String) throws(AutomationFileError) -> String? {
        guard let path = try text(key) else { return nil }
        if let problem = Automation.scriptProblem(path) { throw invalid(key, problem) }
        return path
    }

    mutating func inboxRule(_ key: String) throws(AutomationFileError) -> AutomationInboxRule {
        guard let text = try text(key) else { return .whenSomethingToDo }
        guard let rule = AutomationInboxRule(rawValue: text) else {
            let names = AutomationInboxRule.allCases.map(\.rawValue).joined(separator: ", ")
            throw invalid(key, "must be one of: \(names)")
        }
        return rule
    }

    mutating func agent(_ key: String) throws(AutomationFileError) -> AgentKind {
        guard let text = try text(key) else { return .impliedAgent }
        let offered = AgentKind.offered(for: .automations)
        guard let agent = AgentKind(rawValue: text), offered.contains(agent) else {
            throw invalid(key, "must be one of: \(offered.map(\.rawValue).joined(separator: ", "))")
        }
        return agent
    }

    mutating func model(_ key: String) throws(AutomationFileError) -> String? {
        guard let model = try text(key) else { return nil }
        // It goes on the agent's command line, where a leading dash would read as a flag.
        let isOneWord = !model.isEmpty && !model.hasPrefix("-") && !model.contains(where: \.isWhitespace)
        guard isOneWord else { throw invalid(key, "must be one word, like sonnet") }
        return model
    }

    mutating func tools(_ key: String) throws(AutomationFileError) -> [String] {
        guard let value = value(key) else { return [] }
        guard case .array(let items) = value else { throw invalid(key, "must be a list of tool names") }
        var tools: [String] = []
        for item in items {
            guard case .string(let tool) = item, !tool.isEmpty else {
                throw invalid(key, "must be a list of tool names")
            }
            if !tools.contains(tool) { tools.append(tool) }
        }
        return tools
    }

    mutating func schedule(_ key: String) throws(AutomationFileError) -> AutomationSchedule {
        guard let value = value(key) else { throw Self.error(.missingKey(prefix + key)) }
        guard case .object(let object) = value else { throw invalid(key, "must be an object with \"kind\"") }
        var when = AutomationFields(object: object, prefix: "\(key).")
        let schedule = try when.scheduleKind()
        try when.rejectUnknownKeys()
        return schedule
    }

    private mutating func scheduleKind() throws(AutomationFileError) -> AutomationSchedule {
        switch try requiredText("kind") {
        case "manual": return .manual
        case "10min": return .everyTenMinutes
        case "hour": return .everyHour
        case "day": return .daily(try time())
        case "weekdays": return .weekdays(try time())
        case "mondays": return .mondays(try time())
        case "custom":
            let text = try requiredText("cron")
            do {
                return .custom(try AutomationCron(parsing: text))
            } catch {
                throw invalid("cron", error.message)
            }
        default:
            throw invalid("kind", "must be one of: manual, 10min, hour, day, weekdays, mondays, custom")
        }
    }

    private mutating func time() throws(AutomationFileError) -> AutomationTime {
        guard let time = AutomationTime(text: try requiredText("time")) else {
            throw invalid("time", "must be a time like 08:00")
        }
        return time
    }

    func rejectUnknownKeys() throws(AutomationFileError) {
        if let unknown = object.keys.filter({ !read.contains($0) }).min() {
            throw Self.error(.unknownKey(prefix + unknown))
        }
    }
}
