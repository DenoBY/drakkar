import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

struct WorkspaceSetupTests {
    @Test func aFailureSaysNeitherItsOutputNorTheFileItNames() {
        let path = "/Users/me/shop/.drakkar/workspace/setup.sh"
        let results: [WorkspaceCommandRun.Result] = [
            .couldNotStart(reason: "\(path): no such file"), .keptChanges(path: path),
        ]
        for result in results {
            let setup = WorkspaceSetup(endedWith: result, holdsAgent: true)
            #expect(setup.state == .failed && setup.agent == .held && setup.reason?.hasSuffix(".") == true)
            #expect(setup.reason?.contains("/") == false)
        }
    }

    @Test func onlyAnAgentThatWaitedIsHeld() {
        for result in [WorkspaceCommandRun.Result.succeeded, .notApproved] {
            let setup = WorkspaceSetup(endedWith: result, holdsAgent: true)
            #expect(setup.agent == nil && setup.actions.isEmpty && setup.reason == nil)
        }
        let runs = WorkspaceSetup(endedWith: .failed(status: 1), holdsAgent: false)
        #expect(runs.state == .failed && runs.agent == nil && runs.actions.isEmpty)
    }

    @Test func severalProjectsNameEachAndNoSingleReason() {
        let both = WorkspaceSetup(failures: [("api", .cancelled), ("web", .failed(status: 1))], holdsAgent: true)
        #expect(both.state == .failed && both.projects == ["api", "web"] && both.reason == nil)
        let one = WorkspaceSetup(failures: [("web", .failed(status: 1))], holdsAgent: true)
        #expect(one.projects == ["web"] && one.reason == "It exited with code 1.")
        #expect(WorkspaceSetup(failures: [("api", .cancelled)], holdsAgent: true).state == .stopped)
    }

    @Test func aStateOfANewerHostIsRead() throws {
        let told = JSONValue.object(["state": "dreaming", "actions": ["nap"], "agent": "elsewhere"])
        let setup = try told.decode(WorkspaceSetup.self)
        #expect(setup.state.rawValue == "dreaming" && setup.actions.map(\.rawValue) == ["nap"])
    }
}
