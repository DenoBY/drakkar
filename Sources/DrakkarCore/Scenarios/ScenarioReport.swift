#if DEBUG
import Foundation

/// What one run of an end-to-end scenario did, step by step: the `report.json` that
/// `Scripts/scenarios.sh` collects.
///
/// The run writes it after every step, so a run that hangs or crashes still leaves the steps it got through.
package struct ScenarioReport: Codable, Sendable, Equatable {
    /// How the run ended, or that it has not ended yet.
    package enum Status: String, Codable, Sendable {
        case running
        case pass
        case fail
    }

    /// Where the run stopped, as the last stdout line names it.
    package struct Failure: Codable, Sendable, Equatable {
        /// Title of the step that failed.
        package var step: String
        package var message: String

        package init(step: String, message: String) {
            self.step = step
            self.message = message
        }
    }

    package var scenario: String
    package var status: Status
    package var startedAt: Date
    /// Seconds from the start to the end of the run; up to the last step while it runs.
    package var seconds: Double
    package var steps: [ScenarioStepRecord]
    package var failure: Failure?
    /// Remarks that do not fail the run, such as a screenshot the script did not take.
    package var notes: [String]

    /// Starts the report of a run of `scenario`.
    package init(scenario: String, startedAt: Date) {
        self.scenario = scenario
        status = .running
        self.startedAt = startedAt
        seconds = 0
        steps = []
        failure = nil
        notes = []
    }

    /// Adds a running step and returns its index for ``pass(_:at:)``, ``fail(_:message:at:)`` and
    /// ``miss(_:message:at:)``.
    package mutating func begin(_ title: String, kind: ScenarioStepRecord.Kind, at date: Date) -> Int {
        steps.append(ScenarioStepRecord(title: title, kind: kind, startedAt: date))
        touch(at: date)
        return steps.count - 1
    }

    /// Marks step `index` passed; `file` names the screenshot a shot step got.
    package mutating func pass(_ index: Int, file: String? = nil, at date: Date) {
        settle(index, status: .pass, message: nil, file: file, at: date)
    }

    /// Marks step `index` failed, and the run with it.
    package mutating func fail(_ index: Int, message: String, at date: Date) {
        settle(index, status: .fail, message: message, file: nil, at: date)
        failRun(step: steps[index].title, message: message, at: date)
    }

    /// Marks the shot step `index` as taken by nobody: a note, not a failure.
    package mutating func miss(_ index: Int, message: String, at date: Date) {
        settle(index, status: .missing, message: message, file: nil, at: date)
        notes.append("\(steps[index].title): \(message)")
    }

    /// Fails the run outside any step, such as when it ran out of time; a running step fails with it.
    package mutating func failRun(step: String, message: String, at date: Date) {
        if let running = steps.lastIndex(where: { $0.status == .running }) {
            settle(running, status: .fail, message: message, file: nil, at: date)
        }
        guard status == .running else { return }
        status = .fail
        failure = Failure(step: step, message: Self.oneLine(message))
        touch(at: date)
    }

    /// Ends a run that did not fail as passed.
    package mutating func finish(at date: Date) {
        if status == .running { status = .pass }
        touch(at: date)
    }

    /// Title of the step still running, if any.
    package var runningStep: String? {
        steps.last { $0.status == .running }?.title
    }

    /// The line the run prints last: `SCENARIO <name> PASS`, or `… FAIL step=<title>: <message>`.
    package var outcomeLine: String {
        switch status {
        case .pass: "SCENARIO \(scenario) PASS"
        case .running: "SCENARIO \(scenario) FAIL step=\(runningStep ?? "end"): the run did not finish"
        case .fail:
            "SCENARIO \(scenario) FAIL step=\(failure?.step ?? "end"): \(failure?.message ?? "no message")"
        }
    }

    /// The line a launch of `scenario` prints last when it passed and the scenario goes on in another launch:
    /// `SCENARIO <name> RELAUNCH`.
    package static func relaunchLine(_ scenario: String) -> String {
        "SCENARIO \(scenario) RELAUNCH"
    }

    /// The report as `report.json` holds it: pretty-printed, keys sorted, dates in ISO 8601.
    package func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    /// Reads a report that ``encoded()`` wrote.
    package static func decoded(from data: Data) throws -> ScenarioReport {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(ScenarioReport.self, from: data)
    }

    private mutating func settle(
        _ index: Int,
        status: ScenarioStepRecord.Status,
        message: String?,
        file: String?,
        at date: Date
    ) {
        guard steps.indices.contains(index) else { return }
        steps[index].status = status
        steps[index].message = message.map(Self.oneLine)
        steps[index].file = file
        steps[index].seconds = Self.rounded(date.timeIntervalSince(steps[index].startedAt))
        touch(at: date)
    }

    private mutating func touch(at date: Date) {
        seconds = Self.rounded(date.timeIntervalSince(startedAt))
    }

    /// Messages go on one stdout line.
    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    private static func rounded(_ seconds: TimeInterval) -> Double {
        (max(0, seconds) * 1000).rounded() / 1000
    }
}

/// One step of a ``ScenarioReport``.
package struct ScenarioStepRecord: Codable, Sendable, Equatable {
    /// What the step is for.
    package enum Kind: String, Codable, Sendable {
        /// Sets up data the user has no window for, such as a repository on disk.
        case prepare
        /// Does what the user does and checks what follows.
        case step
        /// Asks for a screenshot of a window.
        case shot
    }

    /// How the step ended, or that it is still running.
    package enum Status: String, Codable, Sendable {
        case running
        case pass
        case fail
        /// A shot nobody took.
        case missing
    }

    package var title: String
    package var kind: Kind
    package var status: Status
    package var startedAt: Date
    package var seconds: Double
    package var message: String?
    /// The screenshot's file name in `shots/`, for a shot that was taken.
    package var file: String?

    /// Starts a running step.
    package init(title: String, kind: Kind, startedAt: Date) {
        self.title = title
        self.kind = kind
        status = .running
        self.startedAt = startedAt
        seconds = 0
        message = nil
        file = nil
    }
}
#endif
