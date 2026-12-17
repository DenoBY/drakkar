#if DEBUG
import DrakkarCore
import Foundation
import Testing

private let start = Date(timeIntervalSince1970: 1_800_000_000)

@Test("A run whose steps all pass ends PASS with each step's time")
func passingRun() {
    var report = ScenarioReport(scenario: "workspace", startedAt: start)
    let prepare = report.begin("Make the repository", kind: .prepare, at: start)
    report.pass(prepare, at: start + 0.25)
    let shot = report.begin("Screenshot 01-opened", kind: .shot, at: start + 0.25)
    report.pass(shot, file: "01-opened.png", at: start + 1)
    report.finish(at: start + 2)
    #expect(report.status == .pass)
    #expect(report.outcomeLine == "SCENARIO workspace PASS")
    #expect(report.steps.map(\.status) == [.pass, .pass])
    #expect(report.steps[0].seconds == 0.25)
    #expect(report.steps[1].file == "01-opened.png")
    #expect(report.seconds == 2)
}

@Test("A failed step fails the run, names the step and keeps the message on one line")
func failingRun() {
    var report = ScenarioReport(scenario: "split-close", startedAt: start)
    let step = report.begin("Press ⌘W", kind: .step, at: start)
    report.fail(step, message: "expected Close the pane? asked,\ngot nil", at: start + 15)
    report.finish(at: start + 16)
    #expect(report.status == .fail)
    #expect(
        report.failure == ScenarioReport.Failure(step: "Press ⌘W", message: "expected Close the pane? asked, got nil")
    )
    #expect(report.outcomeLine == "SCENARIO split-close FAIL step=Press ⌘W: expected Close the pane? asked, got nil")
}

@Test("A missing screenshot is a note, not a failure")
func missingShot() {
    var report = ScenarioReport(scenario: "workspace", startedAt: start)
    let shot = report.begin("Screenshot 02-created", kind: .shot, at: start)
    report.miss(shot, message: "no picture within 10 s", at: start + 10)
    report.finish(at: start + 10)
    #expect(report.status == .pass)
    #expect(report.steps[0].status == .missing)
    #expect(report.notes == ["Screenshot 02-created: no picture within 10 s"])
}

@Test("Running out of time fails the step still running, and only the first failure counts")
func timeout() {
    var report = ScenarioReport(scenario: "workspace", startedAt: start)
    let step = report.begin("Click Create workspace", kind: .step, at: start)
    #expect(report.runningStep == "Click Create workspace")
    report.failRun(step: "Click Create workspace", message: "the scenario ran out of its 120 s", at: start + 120)
    report.failRun(step: "end", message: "the main thread stopped answering", at: start + 130)
    #expect(report.steps[step].status == .fail)
    #expect(report.runningStep == nil)
    #expect(report.failure?.message == "the scenario ran out of its 120 s")
    report.finish(at: start + 131)
    #expect(report.status == .fail)
}

@Test("A report that never finished reads as a failure of its running step")
func unfinished() {
    var report = ScenarioReport(scenario: "workspace", startedAt: start)
    _ = report.begin("Open shop", kind: .step, at: start)
    #expect(report.outcomeLine == "SCENARIO workspace FAIL step=Open shop: the run did not finish")
}

@Test("A launch that passed before the scenario's last asks Scripts/scenarios.sh for the next one")
func relaunchLine() {
    #expect(ScenarioReport.relaunchLine("server-connect") == "SCENARIO server-connect RELAUNCH")
}

@Test("report.json reads back as it was written")
func roundTrip() throws {
    var report = ScenarioReport(scenario: "workspace", startedAt: start)
    let step = report.begin("Type fix-login", kind: .step, at: start)
    report.fail(step, message: "expected fix-login, got fix-logi", at: start + 1.5)
    report.finish(at: start + 2)
    let data = try report.encoded()
    #expect(try ScenarioReport.decoded(from: data) == report)
    let text = String(bytes: data, encoding: .utf8) ?? ""
    #expect(text.contains("\"status\" : \"fail\""))
    #expect(text.contains("\"startedAt\" : \"2027-01-15T08:00:00Z\""))
}
#endif
