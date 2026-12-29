#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension TaskListEntry.Status {
    /// The status as Claude Code records it: `pending`, `in_progress`, `completed`.
    init?(_ raw: String) {
        switch raw {
        case "pending": self = .pending
        case "in_progress": self = .inProgress
        case "completed": self = .completed
        default: return nil
        }
    }
}

/// What a task-list call does to the list, from its input and, once it came, its result.
enum TaskListEffect: Sendable, Hashable {
    /// `TaskCreate`; the id comes with the result.
    case create(subject: String, id: String?)
    /// `TaskUpdate`; `status` is `deleted` for a task that leaves the list.
    case update(id: String, status: String?, subject: String?)
    /// `TodoWrite` with the whole list, or `TaskList` once its result came.
    case replace([TaskListEntry])
    /// `TaskList` before its result.
    case list

    static let tools: Set<String> = ["TaskCreate", "TaskUpdate", "TaskList", "TodoWrite"]

    /// The effect of a call to `name` with `input`; `nil` for other tools.
    init?(name: String, input: [String: JSONValue]?) {
        let field = { (key: String) in input?[key]?.text }
        switch name {
        case "TaskCreate":
            self = .create(subject: field("subject") ?? "", id: nil)
        case "TaskUpdate":
            guard let id = field("taskId") else { return nil }
            self = .update(id: id, status: field("status"), subject: field("subject"))
        case "TaskList":
            self = .list
        case "TodoWrite":
            guard case .array(let todos)? = input?["todos"] else { return nil }
            self = .replace(
                todos.enumerated().compactMap { index, todo in
                    guard case .object(let fields) = todo, let status = fields["status"]?.text,
                        let status = TaskListEntry.Status(status)
                    else { return nil }
                    return TaskListEntry(id: "\(index + 1)", subject: fields["content"]?.text ?? "", status: status)
                }
            )
        default:
            return nil
        }
    }

    /// The effect with what the result adds: the id of a created task, the list `TaskList` printed.
    func completed(by result: ToolUseResult?) -> Self {
        switch self {
        case .create(let subject, _):
            return .create(subject: result?.createdTask?.subject ?? subject, id: result?.createdTask?.id)
        case .update(let id, let status, let subject):
            return .update(id: id, status: status ?? result?.newStatus, subject: subject)
        case .list:
            return result?.tasks.map(Self.replace) ?? self
        case .replace:
            return self
        }
    }
}

/// Claude's task list as the transcript builds it up, call by call.
struct TaskListState {
    private(set) var entries: [TaskListEntry] = []
    private(set) var isKnown: Bool
    /// Tasks created before their result came, which carries the id.
    private var unnamed = 0

    init(isKnown: Bool = true) {
        self.isKnown = isKnown
    }

    /// Applies `effect`; returns the ids of the tasks it touched.
    mutating func apply(_ effect: TaskListEffect) -> [String] {
        switch effect {
        case .create(let subject, let id):
            let id =
                id
                ?? {
                    unnamed += 1
                    return "new-\(unnamed)"
                }()
            entries.removeAll { $0.id == id }
            entries.append(TaskListEntry(id: id, subject: subject, status: .pending))
            return [id]
        case .update(let id, let status, let subject):
            guard let index = entries.firstIndex(where: { $0.id == id }) else {
                // The task was created in an earlier session: what the update says is all there is.
                guard let status = status.flatMap(TaskListEntry.Status.init) else { return [] }
                entries.append(TaskListEntry(id: id, subject: subject ?? "Task #\(id)", status: status))
                return [id]
            }
            if status == "deleted" {
                entries.remove(at: index)
                return []
            }
            if let status = status.flatMap(TaskListEntry.Status.init) {
                entries[index].status = status
            }
            if let subject, !subject.isEmpty {
                entries[index].subject = subject
            }
            return [id]
        case .replace(let list):
            entries = list
            isKnown = true
            return list.map(\.id)
        case .list:
            return entries.map(\.id)
        }
    }

    /// The change after calls that touched `ids`.
    func change(touching ids: Set<String>) -> TaskListChange {
        TaskListChange(
            tasks: entries.filter { ids.contains($0.id) },
            done: entries.count { $0.status == .completed },
            inProgress: entries.count { $0.status == .inProgress },
            open: entries.count { $0.status == .pending }
        )
    }
}
