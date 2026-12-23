import AppKit
import DrakkarCore
import DrakkarState

/// How a copy shows as a review target: its name, the second line of its row, status dot and counts,
/// the same as its row in the Workspaces sidebar.
struct ReviewTargetLook: Equatable {
    var name: String
    var note: String
    var dot: DotStyle
    var noteColor: RGBA
    var additions: Int
    var deletions: Int

    init(_ workspace: WorkspaceModel, in project: ProjectStore) {
        if workspace.isMain {
            let status = project.mainStatus
            name = project.mainName
            note = project.mainNote
            dot = project.mainTabs.isEmpty ? .idle : status.dotStyle
            noteColor = status == .needsYou ? Theme.Color.statusWaiting : Theme.Color.textMuted
        } else {
            let status = project.status(of: workspace)
            name = project.shortName(of: workspace)
            note = project.note(for: workspace)
            dot = project.tabState.tab(for: workspace) == nil ? .idle : status.dotStyle
            if workspace.isMerged, status == .done { dot = .done }
            noteColor = status == .needsYou ? Theme.Color.statusWaiting : Theme.Color.textMuted
        }
        additions = workspace.isMerged ? 0 : workspace.additions
        deletions = workspace.isMerged ? 0 : workspace.deletions
    }

    /// Takes the counts of the changes the review read, untracked files left out as CHANGED FILES counts
    /// them, so the header and the list agree; the sidebar's counts stay while they are read, when they
    /// measure the same comparison.
    ///
    /// The header counts the whole copy, whatever project the panel shows.
    mutating func useCounts(of store: ReviewStore) {
        let keepsListCounts =
            store.changes?.allFiles.isEmpty != false && store.isLoading && store.showsWorkspaceListCounts
        guard !store.isTargetMerged, !keepsListCounts else { return }
        let groups = store.targetGroups
        additions = groups.additions
        deletions = groups.deletions
    }

    /// `+56 −8`, or `±0` without changes, in the colours of added and removed lines.
    func counts(font: NSFont) -> NSAttributedString {
        Self.counts(additions, deletions, font: font)
    }

    /// `+38 −6`, or `±0` without changes, in the colours of added and removed lines: the counts of the panel's header,
    /// and each project's in the list of its project picker.
    static func counts(_ additions: Int, _ deletions: Int, font: NSFont) -> NSAttributedString {
        let text = NSMutableAttributedString()
        func add(_ string: String, _ color: RGBA) {
            text.append(NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color.nsColor]))
        }
        guard additions > 0 || deletions > 0 else {
            add("±0", Theme.Color.textMuted)
            return text
        }
        if additions > 0 { add("+\(additions)", Theme.Color.statusDone) }
        if additions > 0, deletions > 0 { add(" ", Theme.Color.textMuted) }
        if deletions > 0 { add("−\(deletions)", Theme.Color.statusError) }
        return text
    }
}
