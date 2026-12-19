#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Which version of each automation the user was already told changed, as the window reads and notes it.
package protocol AutomationToldLog: Sendable {
    /// Returns whether the window told of `hash` of the automation.
    func toldByApp(_ id: UUID, hash: String) -> Bool

    /// Returns whether the scheduler, which banners only while no window is there, took note of `hash` of the
    /// automation.
    func toldByProgram(_ id: UUID, hash: String) -> Bool

    /// Notes that the window told of `hash` of the automation.
    ///
    /// - Throws: `AutomationStoreError.writeFailed`.
    func noteToldByApp(_ id: UUID, hash: String) throws(AutomationStoreError)
}
