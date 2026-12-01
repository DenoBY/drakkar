/// When the disk the host keeps its data and the projects' workspaces on counts as nearly full, which the machine's
/// `diskSpace` notice tells the user of.
package enum DiskSpace {
    /// Below this much free space the disk is low: a clone, a workspace's setup or an update of Claude Code or of
    /// drakkar-host takes hundreds of megabytes, and several can run at once.
    static let lowBelow: Int64 = 2 << 30
    /// A low disk is fine again only above this: writes around ``lowBelow`` do not post and dismiss the notice in
    /// turn.
    static let fineAbove: Int64 = 3 << 30
    /// How often the host looks.
    package static let checkInterval: Duration = .seconds(300)

    /// Whether the disk is low with `free` bytes free, given whether it was at the last look.
    static func isLow(free: Int64, wasLow: Bool) -> Bool {
        wasLow ? free <= fineAbove : free < lowBelow
    }
}
