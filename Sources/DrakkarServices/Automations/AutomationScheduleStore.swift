import DrakkarModel
import Foundation

/// The times a schedule counts from; only the background program changes them.
package protocol AutomationScheduleStore: Sendable {
    /// Returns the moment the schedule of `id` counts firings from: what `Automation.firing` takes as `since`.
    ///
    /// The first call remembers `now`, so that a new automation does not start at once for a firing from before
    /// it existed.
    ///
    /// - Parameters:
    ///   - id: The automation.
    ///   - now: The current moment.
    /// - Returns: The start of the last run, the last firing given up on, or the moment it was first seen.
    /// - Throws: `AutomationStoreError.writeFailed`.
    func since(of id: UUID, now: Date) async throws(AutomationStoreError) -> Date

    /// Records that a run of `id` started at `date`.
    ///
    /// - Throws: `AutomationStoreError.writeFailed`.
    func recordRun(of id: UUID, at date: Date) async throws(AutomationStoreError)

    /// Records a firing of `id` that went past its limit, so that the schedule stops asking about it.
    ///
    /// - Throws: `AutomationStoreError.writeFailed`.
    func recordMissed(of id: UUID, firing: Date) async throws(AutomationStoreError)
}

/// ``AutomationScheduleStore`` on `automation-schedule.json`, the one file the background program writes.
package actor FileAutomationScheduleStore: AutomationScheduleStore {
    private let file: AutomationStateFile<AutomationScheduleTimes>

    /// Creates a store; nothing is read until asked.
    ///
    /// - Parameter folder: Drakkar's Application Support folder.
    package init(folder: AppSupportFolder) {
        file = AutomationPlaces(folder: folder).schedule
    }

    package func since(of id: UUID, now: Date) throws(AutomationStoreError) -> Date {
        if let since = file.read()[id].since { return since }
        try change { $0[id].since = now }
        return now
    }

    package func recordRun(of id: UUID, at date: Date) throws(AutomationStoreError) {
        try change {
            $0[id].lastRun = date
            $0[id].since = date
        }
    }

    package func recordMissed(of id: UUID, firing: Date) throws(AutomationStoreError) {
        try change { $0[id].since = firing }
    }

    private func change(_ body: (inout AutomationScheduleTimes) -> Void) throws(AutomationStoreError) {
        do throws(PersistenceError) {
            try file.update(body)
        } catch {
            throw AutomationStoreError(error)
        }
    }
}
