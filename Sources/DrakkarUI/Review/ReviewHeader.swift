import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// `● fix-reattach [ Uncommitted | vs main ▾ ]  +56 −8 · 3 files  2 commits ahead of main
/// needs you` and the view switch.
final class ReviewHeader: Surface {
    let modes = SegmentedControl(
        [
            Segment("Whole file", key: "w"),
            Segment("Changes", key: "c"),
            Segment("Final", key: "f", hint: "The code as it will be: no +/−, markers in the margin"),
        ],
        selectedIndex: 0,
        size: .medium
    )
    let compare = ReviewCompareSwitch()
    /// `All projects ▾` of a copy of several repositories.
    let picker = ReviewProjectPicker()
    let status = DottedLink(font: DesignTokens.Text.small.nsFont, color: Theme.Color.textBody)
    /// `2 commits ahead of main`: opens the Git log.
    let commits = DottedLink(font: DesignTokens.Text.small.nsFont, color: Theme.Color.textMuted)
    private let dot = StatusDotView(.idle, diameter: Metrics.dotLarge)
    private let name = TextLabel("", font: Typography.monoRow, color: Theme.Color.textPrimary)
    /// `in fix-reattach` after an agent's copy: the copy it was made from.
    private let parent = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let stats = TextLabel("", font: ReviewType.mono12, color: Theme.Color.textMuted)
    /// The parts left of the view switch that `show` asks for; `layout` hides what does not fit.
    private var shown: Set<ObjectIdentifier> = []

    init() {
        super.init(background: Theme.Color.surfaceChrome)
        dividers = [.bottom]
        [dot, name, parent, picker, compare, stats, commits, status, modes].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(store: ReviewStore, project: ProjectStore, target: WorkspaceModel, offline: OfflineMachine?) {
        let agentStatus = target.isMain ? project.mainStatus : project.status(of: target)
        dot.style = target.isMain || project.tabState.tab(for: target) != nil ? agentStatus.dotStyle : .idle
        if target.isMerged, agentStatus == .done { dot.style = .done }
        dot.isHidden = dot.style == .idle || dot.style == .hidden
        dot.showsHalo = dot.style == .working
        name.stringValue = store.name(of: target)
        // An agent's copy names the copy it was made from; a child workspace its parent, `in login-redirect`,
        // whoever made it.
        let madeFrom =
            target.ownerName != nil
            ? target.parentPath.flatMap(project.workspace(at:)) : project.mergeParent(of: target)
        parent.stringValue = madeFrom.map { "in " + store.name(of: $0) } ?? ""
        parent.isHidden = madeFrom == nil
        let base = store.compareBase
        // A commit is one project's: the picker goes with the project rows.
        picker.isHidden = !store.showsProjects || store.shownCommit != nil
        let shownProject = store.shownProject
        picker.show(store.targetProjects.first { $0.prefix == shownProject }?.name ?? "All projects")
        let label = store.compareLabel
        // Without a base there is nothing but uncommitted changes to show.
        compare.isHidden = label == nil && store.shownCommit == nil
        if let commit = store.shownCommit {
            // The commit's chip stands in for the switch until its ×.
            compare.showCommit(commit, against: store.shownCommitParent)
        } else if let label {
            compare.show(store.comparison, label: label)
        }
        // As CHANGED FILES and the target chip count: untracked files left out.
        let groups = store.groups
        let counts =
            store.isTargetMerged
            ? RichText.counts(0, 0, font: ReviewType.mono12)
            : RichText.counts(groups.additions, groups.deletions, font: ReviewType.mono12)
        counts.add(
            " · " + plural(groups.tracked.count, "file", "files"),
            ReviewType.mono12,
            Theme.Color.textMuted
        )
        stats.attributedStringValue = counts.value
        stats.isHidden = store.files.isEmpty && !store.isTargetMerged
        let ahead = plural(store.commitsAhead, "commit", "commits")
        commits.isHidden = store.comparison != .sinceBase || store.commitsAhead == 0
        // Against the parent's branch the parent goes by its name, as in Merge into login-redirect.
        let into = store.mergeTarget(of: target)
        let baseName = into.isParent && base == into.branch ? into.name : base ?? ""
        commits.label.stringValue =
            store.comparesWithOwnRemote ? "\(ahead) not pushed" : "\(ahead) ahead of \(baseName)"
        commits.toolTip = nil
        if store.showsProjects, shownProject == nil {
            // Each project is ahead of its own base: the hint names them.
            commits.label.stringValue = "\(store.commitsAhead) ahead"
            commits.toolTip = store.projectsAheadHint
        }
        commits.needsDisplay = true
        // The switch says what your branch shows; a workspace links to its agent.
        status.isHidden = target.isMain
        status.label.stringValue = project.note(for: target)
        status.label.color =
            agentStatus == .needsYou && !target.isMain ? Theme.Color.statusWaiting : Theme.Color.textBody
        if store.isGroup(target), store.shownGroupConflict(of: target) != nil {
            // Until the conflict is resolved, the stopped merge outweighs the agent's word.
            dot.style = .error
            dot.isHidden = false
            dot.showsHalo = false
            status.label.stringValue = "merge stopped"
            status.label.color = Theme.Color.statusError
        }
        if offline != nil {
            // What the agent did last, greyed: the server tells nothing new meanwhile.
            dot.style = .quiet
            dot.isHidden = false
            dot.showsHalo = false
            let note = project.note(for: target)
            status.label.stringValue = note.isEmpty ? "offline" : "offline · was \(note)"
            status.label.color = Theme.Color.textMuted
        }
        status.needsDisplay = true
        shown = Set(leftViews.filter { !$0.isHidden }.map(ObjectIdentifier.init))
        needsLayout = true
    }

    /// The view switch stays whole on the right; the parts on its left end before it, giving up room as
    /// ``ReviewHeaderFit`` plans.
    override func layout() {
        super.layout()
        let gap = ReviewMetrics.headerGap
        // The band above the bottom divider: its middle is the tab strip's line.
        let height = bounds.height - 1
        let modesSize = modes.fittingSize
        let modesX = bounds.width - DesignTokens.Space.s16 - modesSize.width
        modes.frame = NSRect(
            x: modesX,
            y: (height - modesSize.height) / 2,
            width: modesSize.width,
            height: modesSize.height
        )
        var x = DesignTokens.Space.s16
        // Without a file shown there is no view switch: the left side has the whole header.
        let end = modes.isHidden ? bounds.width - DesignTokens.Space.s16 : modesX - gap
        let parts = leftParts()
        let widths = ReviewHeaderFit.plan(budget: end - x, parts: parts.map(\.1))
        var placedAny = false
        for ((view, part), width) in zip(parts, widths) {
            view.isHidden = width == nil
            if view === name { dot.isHidden = width == nil || !shown.contains(ObjectIdentifier(dot)) }
            guard var width else { continue }
            if placedAny { x += part.gap }
            placedAny = true
            if view === name, !dot.isHidden {
                place(dot, x: x, height: height)
                x += Self.dotLead
                width -= Self.dotLead
            }
            if view is DottedLink {
                let linkHeight = view.fittingSize.height
                view.frame = NSRect(x: x, y: (height - linkHeight) / 2 + 1, width: width, height: linkHeight)
            } else {
                place(view, x: x, height: height, width: width)
            }
            x += width
        }
        name.toolTip = name.frame.width < name.fittingWidth ? name.stringValue : nil
        parent.toolTip = parent.frame.width < parent.fittingWidth ? parent.stringValue : nil
    }

    /// The dot before the name and the space after it.
    private static let dotLead = Metrics.dotLarge + DesignTokens.Space.s8

    /// Everything left of the view switch from the left, the dot and the name first.
    private var leftViews: [NSView] {
        [dot, name, parent, picker, compare, stats, commits, status]
    }

    /// The shown parts left of the view switch, as wide as they want to be, and how each gives up room: the
    /// switch's branch and then the project picker's name down to a few characters at each end; the links
    /// from the end, then the counts, the parent, the name with its dot, which the target chip of the sidebar
    /// repeats; the compare switch and the picker, controls, shorten their words last.
    private func leftParts() -> [(NSView, ReviewHeaderFit.Part)] {
        typealias Part = ReviewHeaderFit.Part
        let gap = ReviewMetrics.headerGap
        let text = ReviewHeaderFit.Give.shortensThenGoes(to: ReviewHeaderFit.textMinimum)
        let lead = shown.contains(ObjectIdentifier(dot)) ? Self.dotLead : 0
        let all: [(NSView, Part)] = [
            (name, Part(width: lead + name.fittingWidth, gap: 0, gives: text, rank: 3)),
            (parent, Part(width: parent.fittingWidth, gap: DesignTokens.Space.s6, gives: text, rank: 2)),
            (
                picker,
                Part(
                    width: picker.fittingSize.width,
                    gap: gap,
                    gives: .shortens(to: picker.minimumWidth),
                    rank: 4,
                    // Once the branch is at its least, the project's name shortens in the middle before links go.
                    early: ReviewHeaderFit.Early(minimum: picker.shortenedWidth, rank: -1)
                )
            ),
            (
                compare,
                Part(
                    width: compare.fittingSize.width,
                    gap: gap,
                    gives: .shortens(to: compare.minimumWidth),
                    rank: 4,
                    // The copy's branch, which the target chip names, shortens before any link goes, down to a few
                    // characters at each end.
                    early: ReviewHeaderFit.Early(minimum: compare.branchShortenedWidth, rank: -1)
                )
            ),
            (stats, Part(width: stats.fittingWidth, gap: gap, gives: .goes, rank: 1)),
            (commits, Part(width: commits.fittingSize.width, gap: gap, gives: text, rank: 0)),
            (status, Part(width: status.fittingSize.width, gap: gap, gives: text, rank: 0)),
        ]
        return all.filter { $0.0 === name || shown.contains(ObjectIdentifier($0.0)) }
    }
}
