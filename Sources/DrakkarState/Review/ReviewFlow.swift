import DrakkarModel

/// What the parts of a review that run in its dialogs share of it: the copy reviewed, the dialog shown, the latest
/// outcome and whether a merge, push, delete or rollback runs.
@MainActor
protocol ReviewFlow: AnyObject {
    /// The working copy being reviewed.
    var target: WorkspaceModel? { get }
    var dialog: ReviewDialog? { get set }
    /// Changes every time another dialog is shown.
    var dialogGeneration: Int { get }
    var notice: ReviewNotice? { get set }
    var isRunning: Bool { get set }
    func show(_ dialog: ReviewDialog)
    func closeDialog()
    /// Closes the dialog shown as `generation`; a dialog opened since stays.
    ///
    /// - Returns: True when that dialog was still open.
    @discardableResult
    func closeDialog(ifStill generation: Int) -> Bool
    /// Reads the target's changes again.
    func reload()
    /// True while `workspace` is still a copy of the project.
    func isCurrent(_ workspace: WorkspaceModel) -> Bool
    /// The name Review shows for a copy.
    func name(of workspace: WorkspaceModel) -> String
    /// Runs `body` with the review's outcomes held: what it leaves in ``notice`` is shown once it ends.
    func holdingNotices<Result>(_ body: () async -> Result) async -> Result
}

/// A part of a review that works in its dialogs through the review's ``ReviewFlow``, as the review would.
@MainActor
protocol ReviewFlowPart: AnyObject {
    var flow: (any ReviewFlow)? { get }
}

extension ReviewFlowPart {
    var target: WorkspaceModel? { flow?.target }

    var dialog: ReviewDialog? {
        get { flow?.dialog }
        set { flow?.dialog = newValue }
    }

    /// The generation of the dialog shown; no dialog matches it once the review is gone.
    var dialogGeneration: Int { flow?.dialogGeneration ?? -1 }

    var notice: ReviewNotice? {
        get { flow?.notice }
        set { flow?.notice = newValue }
    }

    var isRunning: Bool {
        get { flow?.isRunning ?? false }
        set { flow?.isRunning = newValue }
    }

    func show(_ dialog: ReviewDialog) { flow?.show(dialog) }

    func closeDialog() { flow?.closeDialog() }

    @discardableResult
    func closeDialog(ifStill generation: Int) -> Bool { flow?.closeDialog(ifStill: generation) ?? false }

    func reload() { flow?.reload() }

    func isCurrent(_ workspace: WorkspaceModel) -> Bool { flow?.isCurrent(workspace) ?? false }

    func name(of workspace: WorkspaceModel) -> String { flow?.name(of: workspace) ?? workspace.name }

    func holdingNotices<Result>(_ body: () async -> Result) async -> Result {
        guard let flow else { return await body() }
        return await flow.holdingNotices(body)
    }
}
