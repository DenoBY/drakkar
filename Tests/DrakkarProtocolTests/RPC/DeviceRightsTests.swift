import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

struct DeviceRightsTests {
    @Test func openCallsAreExactlyThese() {
        #expect(
            DeviceRights.calls.sorted() == [
                "agent.answerAsk", "agent.begin", "agent.close", "agent.file.upload", "agent.interrupt",
                "agent.model.set", "agent.models", "agent.pendingAsk", "agent.queue.send", "agent.returnAsk",
                "agent.say",
                "agentSetup.auth.status",
                "automation.find", "automation.follow", "automation.list", "automation.output", "automation.read",
                "automation.request", "automation.result", "automation.running", "automation.runs",
                "automation.stopFollowing",
                "backlog.change", "backlog.load",
                "changes.content", "changes.diff", "changes.list", "changes.summary",
                "conversations.earlier", "conversations.follow", "conversations.item", "conversations.list",
                "conversations.rename", "conversations.stop",
                "events.subscribe", "events.unsubscribe",
                "host.initialize",
                "inbox.archive", "inbox.delete", "inbox.freePoint", "inbox.get", "inbox.list", "inbox.markSeen",
                "inbox.restore", "inbox.rows", "inbox.takePoint",
                "notices.dismiss", "notices.list",
                "places.list",
                "power.status",
                "projects.actOnSetup",
                "projects.agentWorktrees", "projects.deleteFacts", "projects.deleteWorkspace", "projects.list",
                "projects.renameWorkspace",
                "projects.undoDelete", "projects.workspaces",
                "push.settings",
                "review.notes.change", "review.notes.load",
                "terminal.attach", "terminal.control.take", "terminal.detach", "terminal.list",
                "terminal.paste.upload", "terminal.resize", "terminal.signal", "terminal.snapshot",
                "workspace.list",
            ]
        )
    }

    @Test func noCallThatAllowsASetupOrRunsACommandIsOpen() {
        let closed = [
            "preferences.change", "preferences.apply", "agent.settings", "agent.applied", "agent.tool",
            "workspace.settings.save", "workspace.create", "workspace.createGroup", "workspace.script.run",
            "projects.tellSetups", "push.userSeen",
        ]
        for method in closed { #expect(!DeviceRights.calls.contains(method), "\(method)") }
        #expect(!DeviceRights.topics.contains(.agentStarts) && !DeviceRights.topics.contains(.preferences))
    }

    @Test func openTopicsAreExactlyThese() {
        #expect(
            DeviceRights.topics.map(\.rawValue).sorted() == [
                "agents", "automations", "backlog", "git", "inbox", "limits", "machine", "notices", "openTabs",
                "pendingAsks", "reviewNotes", "runs", "servers", "setups", "terminals", "workspaces",
            ]
        )
    }

    @Test func onlyRequestsOfTheUserToTheSchedulerAreOpen() {
        let id = UUID()
        let open: [AutomationRequest.Action] = [
            .runNow(automationID: id), .stop(runID: id), .stopAll, .answer(itemID: id, label: "Yes"),
        ]
        let closed: [AutomationRequest.Action] = [
            .startTask(AutomationTaskRequest(runID: id, title: "t", prompt: "p")), .showItem(id),
            .adoptSchedule(automationID: id, lastRun: nil, since: nil),
        ]
        #expect(open.allSatisfy(DeviceRights.mayAsk))
        #expect(!closed.contains(where: DeviceRights.mayAsk))
    }
}
