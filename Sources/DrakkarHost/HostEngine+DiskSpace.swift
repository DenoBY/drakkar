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
}
