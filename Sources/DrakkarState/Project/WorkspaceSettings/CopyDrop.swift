/// What a line of the files dropped on a group does.
package enum CopyDrop: Equatable {
    /// Share with all machines, asking first which version stays when they differ.
    case share
    /// Keep on this machine only.
    case keepOwn

    /// What a drop of `row` does.
    ///
    /// - Parameters:
    ///   - row: The line dropped.
    ///   - target: The group under the pointer: true for the files on every machine, false for the machine's own,
    ///     `nil` for neither.
    ///   - canDrop: True when a drop of `row` on the other group does something.
    /// - Returns: `nil` when the drop does nothing: on its own group, on neither, or a line that cannot go.
    package static func action(of row: WorkspaceCopyRow, on target: Bool?, canDrop: Bool) -> CopyDrop? {
        guard canDrop, let target, target != row.isShared else { return nil }
        return target ? .share : .keepOwn
    }
}

extension WorkspaceSettingsMachines {
    /// A drop of `row` on a group of the files: on the files on every machine it is shared, as Share with all
    /// machines does; on the machine's own a shared line stays on this machine only.
    ///
    /// - Parameters:
    ///   - row: The line dropped.
    ///   - target: True for the files on every machine, false for the machine's own, `nil` for neither.
    package func drop(_ row: WorkspaceCopyRow, on target: Bool?) {
        switch CopyDrop.action(of: row, on: target, canDrop: showsMachines && form.canMove(row) && canDrop(row)) {
        case .share: askToShare(row)
        case .keepOwn: form.move(row, shared: false)
        case nil: break
        }
    }
}
