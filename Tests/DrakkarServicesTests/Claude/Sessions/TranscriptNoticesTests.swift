import Foundation
import Testing

@testable import DrakkarModel
@testable import DrakkarServices

private typealias Fixture = TranscriptFixtures

private func parse(_ records: [[String: Any]]) -> [TranscriptItem] {
    TranscriptParser.parse(Fixture.jsonl(records))
}

private func entry(_ id: String, _ subject: String, _ status: TaskListEntry.Status) -> TaskListEntry {
    TaskListEntry(id: id, subject: subject, status: status)
}

@Suite("Task list calls")
struct TaskListTests {
    @Test("Consecutive task calls fold into the tasks they touched, an update named by its created task")
    func createAndUpdate() {
        let items = parse([
            Fixture.assistant("a1", [Fixture.toolUse("t1", "TaskCreate", ["subject": "Write a", "description": "-"])]),
            Fixture.result("u1", "t1", "Task #1 created", toolUseResult: ["task": ["id": "1", "subject": "Write a"]]),
            Fixture.assistant("a2", [Fixture.toolUse("t2", "TaskCreate", ["subject": "Write b", "description": "-"])]),
            Fixture.result("u2", "t2", "Task #2 created", toolUseResult: ["task": ["id": "2", "subject": "Write b"]]),
            Fixture.assistant("a3", [Fixture.toolUse("t3", "TaskUpdate", ["taskId": "1", "status": "in_progress"])]),
            Fixture.result("u3", "t3", "Updated task #1 status"),
            Fixture.assistant("a4", [Fixture.text("Working on it")]),
            Fixture.assistant("a5", [Fixture.toolUse("t5", "TaskUpdate", ["taskId": "1", "status": "completed"])]),
            Fixture.result(
                "u5",
                "t5",
                "Updated task #1 status",
                toolUseResult: ["taskId": "1", "statusChange": ["from": "in_progress", "to": "completed"]]
            ),
        ])
        #expect(
            items == [
                .tasks(
                    TaskListChange(
                        tasks: [entry("1", "Write a", .inProgress), entry("2", "Write b", .pending)],
                        done: 0,
                        inProgress: 1,
                        open: 1
                    )
                ),
                .answer(markdown: "Working on it"),
                .tasks(TaskListChange(tasks: [entry("1", "Write a", .completed)], done: 1, inProgress: 0, open: 1)),
            ]
        )
    }

    @Test("TaskList shows the list it printed; a deleted task leaves the list")
    func listAndDelete() {
        let listed: [String: Any] = [
            "tasks": [
                ["id": "4", "subject": "Old", "status": "completed", "blockedBy": []],
                ["id": "5", "subject": "Next", "status": "pending"],
            ]
        ]
        let items = parse([
            Fixture.assistant("a1", [Fixture.toolUse("t1", "TaskList", [:])]),
            Fixture.result("u1", "t1", "#4 [completed] Old", toolUseResult: listed),
            Fixture.assistant("a2", [Fixture.text("Cleaning up")]),
            Fixture.assistant("a3", [Fixture.toolUse("t3", "TaskUpdate", ["taskId": "4", "status": "deleted"])]),
            Fixture.result("u3", "t3", "Updated task #4 deleted"),
        ])
        #expect(items.count == 3)
        #expect(
            items.first
                == .tasks(
                    TaskListChange(
                        tasks: [entry("4", "Old", .completed), entry("5", "Next", .pending)],
                        done: 1,
                        inProgress: 0,
                        open: 1
                    )
                )
        )
        guard case .tasks(let deleted) = items.last else {
            Issue.record("No change for the deletion")
            return
        }
        #expect(deleted.tasks.isEmpty)
        #expect(deleted.summary == "1 task (1 open)")
    }

    @Test("TodoWrite shows its whole list; a failed task call stays a red call")
    func todoWrite() {
        let todos: [[String: Any]] = [
            ["content": "Read the spec", "status": "completed", "activeForm": "Reading"],
            ["content": "Write the code", "status": "in_progress", "activeForm": "Writing"],
        ]
        let items = parse([
            Fixture.assistant("a1", [Fixture.toolUse("t1", "TodoWrite", ["todos": todos])]),
            Fixture.result("u1", "t1", "Todos have been modified"),
            Fixture.assistant("a2", [Fixture.toolUse("t2", "TaskUpdate", ["taskId": "9", "status": "completed"])]),
            Fixture.result("u2", "t2", "Task not found", isError: true),
        ])
        #expect(
            items.first
                == .tasks(
                    TaskListChange(
                        tasks: [entry("1", "Read the spec", .completed), entry("2", "Write the code", .inProgress)],
                        done: 1,
                        inProgress: 1,
                        open: 0
                    )
                )
        )
        guard items.count == 2, case .toolCall(let failed) = items[1] else {
            Issue.record("The failed call is not shown")
            return
        }
        #expect(failed.state == .failed)
    }

    @Test("The header counts the whole list, leaving out empty counts")
    func summary() {
        let change = TaskListChange(tasks: [], done: 1, inProgress: 1, open: 1)
        #expect(change.summary == "3 tasks (1 done, 1 in progress, 1 open)")
        #expect(TaskListChange(tasks: [], done: 0, inProgress: 0, open: 0).summary == "0 tasks")
    }
}

@Suite("Peer messages and recaps")
struct PeerMessageTests {
    @Test("A message from an agent shows with its sender, from a turn or queued while Claude works")
    func peerMessages() {
        let items = parse([
            Fixture.user(
                "u1",
                "Another Claude session sent a message:\n<agent-message from=\"ag1\">Hi there</agent-message>",
                extra: [
                    "isMeta": true,
                    "origin": ["kind": "peer", "from": "ag1", "name": "general-purpose", "body": "Hi there"],
                ]
            ),
            Fixture.attachment(
                "at1",
                [
                    "type": "queued_command", "commandMode": "prompt",
                    "prompt": "<agent-message from=\"uds:/tmp/s.sock\">Status?</agent-message>",
                    "origin": ["kind": "peer", "from": "uds:/tmp/s.sock", "body": "Status?"],
                ]
            ),
        ])
        #expect(
            items == [
                .peerMessage(sender: "general-purpose", text: "Hi there"),
                .peerMessage(sender: "uds:/tmp/s.sock", text: "Status?"),
            ]
        )
    }

    @Test("A final report handed back is not a peer message")
    func handbackIsNotMessage() {
        let items = parse([
            Fixture.user(
                "u1",
                "Another Claude session sent a message: report",
                extra: ["isMeta": true, "origin": ["kind": "peer", "from": "ag1", "handback": true, "body": "Report"]]
            )
        ])
        #expect(items.isEmpty)
    }

    @Test("The recap for a user who was away is kept")
    func recap() {
        let items = parse([
            Fixture.user("u1", "Start"),
            ["type": "system", "subtype": "away_summary", "uuid": "s1", "content": "Built the parser; tests next."],
        ])
        #expect(items.last == .recap("Built the parser; tests next."))
    }
}
