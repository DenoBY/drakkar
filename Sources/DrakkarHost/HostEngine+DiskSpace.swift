import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension HostEngine {
    /// Looks at the free space of the disk of `folder` every `interval` until the task is cancelled, keeping the
    /// machine's `diskSpace` notice standing while it is low.
    ///
    /// - Parameters:
    ///   - folder: A folder on the disk.
    ///   - interval: How long between two looks.
    ///   - mark: The free space the disk is low below.
    package func watchDiskSpace(
        of folder: URL,
        every interval: Duration = DiskSpace.checkInterval,
        lowBelow mark: Int64 = DiskSpace.lowBelow
    ) async {
        var low: Bool?
        while !Task.isCancelled {
            if let free = WorkspaceMover.freeBytes(at: folder) {
                low = noteDiskSpace(free: free, wasLow: low, lowBelow: mark)
            }
            try? await Task.sleep(for: interval)
        }
    }

    /// Posts the machine's `diskSpace` notice when the disk turns low, and dismisses it once there is room again.
    ///
    /// A notice the user dismissed while the disk stays low is not posted again.
    ///
    /// - Parameters:
    ///   - free: The bytes free now.
    ///   - wasLow: Whether the disk was low at the last look; `nil` at the first, which goes by the notice standing
    ///     from before the host started.
    ///   - mark: The free space the disk is low below.
    /// - Returns: Whether the disk is low now.
    func noteDiskSpace(free: Int64, wasLow: Bool?, lowBelow mark: Int64 = DiskSpace.lowBelow) -> Bool {
        let subject = HostNotice.subject(of: .diskSpace)
        let was = wasLow ?? notices.stands(subject: subject)
        let low = DiskSpace.isLow(free: free, wasLow: was, below: mark)
        if low, !was {
            post(HostNotice(at: Timestamp(Date()), kind: .machine, subject: subject, trouble: .diskSpace))
        } else if !low, was {
            dismissNotice(subject: subject)
        }
        return low
    }
}
