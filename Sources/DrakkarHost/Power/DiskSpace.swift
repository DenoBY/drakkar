/// When the disk the host keeps its data and the projects' workspaces on counts as nearly full, which the machine's
/// `diskSpace` notice tells the user of.
package enum DiskSpace {
    /// Below this much free space the disk is low: a clone, a workspace's setup or an update of Claude Code or of
    /// drakkar-host takes hundreds of megabytes, and several can run at once.
    package static let lowBelow: Int64 = 2 << 30
    /// How far above its low mark a low disk must get to be fine again: writes around the mark do not post and dismiss
    /// the notice in turn.
    static let headroom: Int64 = 1 << 30
    /// How often the host looks.
    package static let checkInterval: Duration = .seconds(300)

    /// Whether the disk is low with `free` bytes free, given whether it was at the last look and the free space it
    /// is low below.
    static func isLow(free: Int64, wasLow: Bool, below mark: Int64 = lowBelow) -> Bool {
        wasLow ? free <= mark + headroom : free < mark
    }
}
