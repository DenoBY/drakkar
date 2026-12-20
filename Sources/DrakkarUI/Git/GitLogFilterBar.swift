import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// What the Git log's filter bar leaves to its panel.
protocol GitLogFilterBarDelegate: AnyObject {
    /// A click on `chip`: opens its popover, or closes it when open.
    func filterBar(_ bar: GitLogFilterBar, toggle chip: GitLogChip)
    /// A click on Hide branches or Show branches.
    func filterBarTogglesBranches(_ bar: GitLogFilterBar)
}

/// The Git log's filter bar: Hide branches, the search, the filter chips and Fetch and refresh, wrapping to lines
/// below when the log is narrow.
final class GitLogFilterBar: Surface {
    weak var delegate: (any GitLogFilterBarDelegate)?
    private let store: GitLogStore
    private let search = SearchBox(
        placeholder: "Text or hash",
        font: DesignTokens.Text.small.nsFont,
        iconSize: LogPanelMetrics.searchIcon,
        padding: DesignTokens.Space.s8
    )
    /// The chips in the bar's order; Project shows in a folder of several repositories only.
    private let chips: [(kind: GitLogChip, view: FilterChip)] = [
        (.project, FilterChip(name: "Project")),
        (.branch, FilterChip(name: "Branch")),
        (.user, FilterChip(name: "User")),
        (.date, FilterChip(name: "Date")),
        (.paths, FilterChip(name: "Paths")),
    ]
    /// Fetch and refresh, flush right on the bar's first line.
    private let fetchButton = FetchRefreshButton()
    /// Hide branches / Show branches, first in the bar: lit while the branches column shows.
    private let treeToggle = ChromeButton(icon: .branch, style: .statusIcon)

    init(store: GitLogStore) {
        self.store = store
        super.init()
        dividers = [.bottom]
        search.field.delegate = self
        for (kind, chip) in chips {
            chip.onClick = { [weak self] in
                guard let self else { return }
                delegate?.filterBar(self, toggle: kind)
            }
            chip.onClear = { [weak self] in self?.clear(kind) }
            addSubview(chip)
        }
        addSubview(treeToggle)
        treeToggle.iconSize = TreeControlsMetrics.icon
        treeToggle.onPress = { [weak self] in
            guard let self else { return }
            delegate?.filterBarTogglesBranches(self)
        }
        addSubview(search)
        addSubview(fetchButton)
        fetchButton.onPress = { [weak self] in
            guard let store = self?.store else { return }
            // Not tied to the panel: the fetch finishes when the panel closes.
            Task { await store.fetchAndRefresh() }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The view of `kind`, which its popover opens under.
    func chip(_ kind: GitLogChip) -> FilterChip {
        chips.first { $0.kind == kind }?.view ?? chips[0].view
    }

    /// Shows the filters: each chip's value, the chip whose popover is open, the search's text.
    ///
    /// - Parameters:
    ///   - values: The chips' values, `nil` for a chip without a filter.
    ///   - open: The chip whose popover is open.
    ///   - showsProjects: True in a folder of several repositories, where Project leads the chips.
    func show(values: [GitLogChip: String], open: GitLogChip?, showsProjects: Bool) {
        for (kind, chip) in chips {
            chip.show(value: values[kind], isOpen: open == kind)
        }
        chip(.project).isHidden = !showsProjects
        let text = store.filters.text
        if search.field.stringValue != text { search.field.stringValue = text }
        fetchButton.isFetching = store.isFetching
    }

    /// Lights the toggle while the branches show; its tooltip says what a click does.
    func showTreeToggle(branchesHidden: Bool) {
        treeToggle.isOn = !branchesHidden
        let tip = branchesHidden ? "Show branches" : "Hide branches"
        treeToggle.toolTip = tip
        treeToggle.setAccessibilityLabel(tip)
    }

    /// Places Hide branches, the search, the chips and Fetch and refresh for a bar `width` wide; returns the bar's
    /// height.
    func fit(width: CGFloat) -> CGFloat {
        let shown = chips.map(\.view).filter { !$0.isHidden }
        let frames = Self.frames(
            width: width,
            chips: shown.map(\.fittingWidth),
            toggle: TreeControlsMetrics.button,
            button: FetchRefreshButton.side
        )
        treeToggle.frame = frames.toggle ?? .zero
        search.frame = frames.search
        for (chip, frame) in zip(shown, frames.chips) { chip.frame = frame }
        fetchButton.frame = frames.button ?? .zero
        return frames.height
    }

    private func clear(_ kind: GitLogChip) {
        switch kind {
        case .project: store.filters.projects = []
        case .branch: store.filters.branches = []
        case .user: store.filters.author = nil
        case .date: store.filters.date = nil
        case .paths: store.filters.paths = []
        }
    }

    /// Frames of the filter bar's parts in a log `width` wide, and the bar's height.
    struct Frames: Equatable {
        /// Hide branches, first on the first line; `nil` without it.
        var toggle: NSRect?
        var search: NSRect
        var chips: [NSRect]
        /// Fetch and refresh, flush right on the first line; `nil` without one.
        var button: NSRect?
        var height: CGFloat
    }

    /// Lays out the filter bar as a wrapping row.
    ///
    /// The search gives up room down to its least width, then the chips that still do not fit move to lines below,
    /// so none reaches the details. The toggle starts the first line, 4 before the search; the button keeps its right
    /// end, 8 from what stands before it.
    ///
    /// - Parameters:
    ///   - width: The log column's width.
    ///   - chips: The chips' fitting widths, in order.
    ///   - toggle: The side of Hide branches, `0` without it.
    ///   - button: The side of Fetch and refresh, `0` without it.
    /// - Returns: Frames in the bar's flipped coordinates and its height, 34 per line.
    static func frames(
        width: CGFloat,
        chips: [CGFloat],
        toggle: CGFloat = 0,
        button: CGFloat = 0
    ) -> Frames {
        typealias Dims = LogPanelMetrics
        let pad = DesignTokens.Space.s8
        let inner = max(0, width - pad * 2)
        // The first line starts after the toggle and ends before the button, each with its gap; it never wraps.
        let lead = toggle > 0 ? min(toggle + Dims.filterGap, inner) : 0
        let reserved = button > 0 ? min(button + Dims.buttonGap, max(0, inner - lead)) : 0
        let firstInner = inner - lead - reserved
        let searchLeast = min(Dims.searchMinimum, firstInner)
        let gap = Dims.filterGap
        let widths = chips.map { min($0, inner) }
        // The line of each chip, with the search at its least width on line 0.
        var lineOf: [Int] = []
        var line = 0
        var used = searchLeast
        for chip in widths {
            if used + gap + chip > (line == 0 ? firstInner : inner) {
                line += 1
                used = chip
            } else {
                used += gap + chip
            }
            lineOf.append(line)
        }
        // The search takes back what its line has left, up to its widest.
        let firstLine = zip(widths, lineOf).filter { $0.1 == 0 }.reduce(searchLeast) { $0 + gap + $1.0 }
        let searchWidth = min(Dims.searchMaximum, searchLeast + max(0, firstInner - firstLine))
        let margin = (Dims.filterBar - Dims.chipHeight) / 2
        let pitch = Dims.chipHeight + Dims.filterGap
        var frames = Frames(
            toggle: toggle > 0
                ? NSRect(x: pad, y: (Dims.filterBar - toggle) / 2, width: toggle, height: toggle) : nil,
            search: NSRect(x: pad + lead, y: margin, width: searchWidth, height: Dims.searchHeight),
            chips: [],
            button: button > 0
                ? NSRect(x: width - pad - button, y: (Dims.filterBar - button) / 2, width: button, height: button)
                : nil,
            height: Dims.filterBar + CGFloat(line) * pitch
        )
        var x = pad + lead + searchWidth
        for (index, chip) in widths.enumerated() {
            let isFirst = lineOf[index] > 0 && (index == 0 || lineOf[index - 1] != lineOf[index])
            x = isFirst ? pad : x + gap
            let y = margin + CGFloat(lineOf[index]) * pitch
            frames.chips.append(NSRect(x: x, y: y, width: chip, height: Dims.chipHeight))
            x += chip
        }
        return frames
    }
}

extension GitLogFilterBar: NSTextFieldDelegate {
    func controlTextDidChange(_ notification: Notification) {
        store.filters.text = search.field.stringValue
    }

    /// Esc clears the search, and once it is empty leaves it.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        if search.field.stringValue.isEmpty {
            window?.makeFirstResponder(nil)
        } else {
            search.field.stringValue = ""
            store.filters.text = ""
        }
        return true
    }
}
