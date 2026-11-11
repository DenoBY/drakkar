import DrakkarModel
import Foundation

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
