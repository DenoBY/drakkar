import DrakkarModel
import Foundation

/// The Merge… editor: two versions of a file joined by hand over the version both grew from.
///
/// The left and right columns are read-only; the result in the middle starts as the base. Every
/// place a side changed the base is a change: its lines are taken into the result from a side,
/// ignored, or edited by hand there. A place both sides changed differently is a conflict.
package struct MergeEditorModel: Sendable, Hashable {
    /// One of the two versions being joined.
    package enum Side: Sendable, Hashable {
        case left
        case right

        package var other: Side { self == .left ? .right : .left }
    }

    /// Which sides a bulk operation takes non-conflicting changes from.
    package enum Sides: Sendable, Hashable {
        case left
        case right
        case both

        func include(_ side: Side) -> Bool {
            switch self {
            case .left: side == .left
            case .right: side == .right
            case .both: true
            }
        }
    }

    /// Which sides changed a place, and so how its strip looks and which buttons it has.
    package enum Kind: Sendable, Hashable {
        /// Only this side; the other kept the base.
        case oneSide(Side)
        /// Both, the same way: either side gives the same lines.
        case alike
        /// Both, differently.
        case conflict

        package var isConflict: Bool { self == .conflict }

        /// Whether the side changed the base here: its column marks the change and has buttons.
        package func changes(_ side: Side) -> Bool {
            if case .oneSide(let only) = self { return only == side }
            return true
        }
    }

    /// What became of one side's lines of a change.
    package enum SideState: Sendable, Hashable {
        /// Neither taken nor ignored yet.
        case open
        /// In the result.
        case taken
        /// Declined: the result keeps what it had there.
        case ignored
    }

    /// Where a change stands, by the sides taken into the result.
    package enum Resolution: Sendable, Hashable {
        case untouched
        case left
        case right
        case both
        case ignored
    }

    /// What a change does to the base, and so the colour it waits in.
    package enum ChangeType: Sendable, Hashable {
        /// Lines where the base had none.
        case added
        /// Base lines the side dropped.
        case deleted
        /// Base lines the side changed.
        case modified
        /// Both sides changed the base differently.
        case conflict
    }

    /// The mark beside a result line that differs from the base.
    package enum ResultMarker: Sendable, Hashable {
        /// Joined by Resolve simple.
        case merged
        /// In place of a base line.
        case changed
        /// Past the base lines of its change.
        case added
    }

    /// One place where a side changed the base.
    package struct Change: Sendable, Hashable {
        package let kind: Kind
        package let base: [String]
        package let left: [String]
        package let right: [String]
        /// The lines of a conflict whose sides changed different words, both edits in them; `nil` for
        /// any other change.
        package let merged: [String]?
        /// Lines of the change in the base.
        package let baseRange: Range<Int>
        /// Lines of the change in the left column: its edit, or the base lines it kept.
        package let leftRange: Range<Int>
        /// Lines of the change in the right column: its edit, or the base lines it kept.
        package let rightRange: Range<Int>
        /// Lines of the change in the result; they move as the result is edited.
        package fileprivate(set) var resultRange: Range<Int>
        package fileprivate(set) var leftState = SideState.open
        package fileprivate(set) var rightState = SideState.open
        /// The side taken first: when both are taken, its lines come first.
        package fileprivate(set) var firstTaken: Side?
        /// Whether the result was edited by hand inside the change: that counts as resolving it.
        package fileprivate(set) var isEdited = false
        /// Whether Resolve simple put ``merged`` in the result: both sides count as taken.
        package fileprivate(set) var isMerged = false

        package func lines(of side: Side) -> [String] {
            side == .left ? left : right
        }

        package func state(of side: Side) -> SideState {
            side == .left ? leftState : rightState
        }

        package func range(of side: Side) -> Range<Int> {
            side == .left ? leftRange : rightRange
        }

        /// What the change does to the base; a change both sides made alike is typed by its one edit.
        package var type: ChangeType {
            let lines: [String]
            switch kind {
            case .conflict: return .conflict
            case .oneSide(let side): lines = self.lines(of: side)
            case .alike: lines = left
            }
            if base.isEmpty { return .added }
            return lines.isEmpty ? .deleted : .modified
        }

        /// The side of a conflict still waiting after the other was taken, `nil` in any other state.
        ///
        /// The conflict stays unresolved: the side can go after the taken one or be ignored.
        package var waitingSide: Side? {
            guard kind.isConflict, !isResolved else { return nil }
            if leftState == .taken, rightState == .open { return .right }
            if rightState == .taken, leftState == .open { return .left }
            return nil
        }

        package var resolution: Resolution {
            let left = leftState == .taken
            let right = rightState == .taken
            if kind == .alike, left { return firstTaken == .right ? .right : .left }
            if left, right { return .both }
            if left { return .left }
            if right { return .right }
            return isResolvedBySides ? .ignored : .untouched
        }

        /// Whether nothing more is asked of this change: every side that changed the place taken or ignored, or
        /// the result edited there by hand.
        ///
        /// Taking one side of a conflict leaves the other waiting: it can still go after it or be ignored.
        package var isResolved: Bool {
            isEdited || [Side.left, .right].allSatisfy { !kind.changes($0) || state(of: $0) != .open }
        }

        /// Whether `»` or `«` of the side shows.
        ///
        /// The side changed the place and is neither taken nor ignored; in a conflict with the other
        /// side taken, taking it appends.
        package func canTake(_ side: Side) -> Bool {
            kind.changes(side) && state(of: side) == .open
        }

        /// Whether taking the side adds its lines after the other side's instead of replacing.
        package func takeAppends(_ side: Side) -> Bool {
            kind.isConflict && state(of: side.other) == .taken
        }

        /// Whether `×` of the side shows.
        package func canIgnore(_ side: Side) -> Bool {
            canTake(side) && !isResolved
        }

        /// The words a line of the side changed against the base line in its place, while the side waits.
        ///
        /// Lines pair by position, as `WordDiff` pairs a block; a settled change, a side taken or
        /// ignored and a line without a base line to compare have none.
        ///
        /// - Parameters:
        ///   - side: The side whose line it is.
        ///   - offset: The line's index in `lines(of: side)`.
        /// - Returns: UTF-16 ranges in the line, without spaces at their ends.
        package func changedWords(of side: Side, line offset: Int) -> [Range<Int>] {
            let lines = lines(of: side)
            guard canIgnore(side), base.indices.contains(offset), lines.indices.contains(offset) else { return [] }
            let line = lines[offset]
            return Self.trimmed(WordDiff.changedRanges(old: base[offset], new: line).new, in: line)
        }

        /// The words of a base line that a waiting side changed: what the result, the base until a side is
        /// taken, would lose there.
        ///
        /// - Parameter offset: The line's index in `base`.
        /// - Returns: UTF-16 ranges in the line, sorted, overlaps of the two sides joined, without spaces at
        ///   their ends.
        package func changedBaseWords(line offset: Int) -> [Range<Int>] {
            guard base.indices.contains(offset), leftState != .taken, rightState != .taken else { return [] }
            let line = base[offset]
            let ranges = [Side.left, .right].flatMap { side -> [Range<Int>] in
                let lines = lines(of: side)
                guard canIgnore(side), lines.indices.contains(offset) else { return [] }
                return WordDiff.changedRanges(old: line, new: lines[offset]).old
            }
            var joined: [Range<Int>] = []
            for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
                if let last = joined.last, range.lowerBound <= last.upperBound {
                    joined[joined.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
                } else {
                    joined.append(range)
                }
            }
            return Self.trimmed(joined, in: line)
        }

        /// `ranges` without the spaces and tabs at their ends; a range of spaces only is dropped.
        private static func trimmed(_ ranges: [Range<Int>], in line: String) -> [Range<Int>] {
            let units = Array(line.utf16)
            let isSpace = { (unit: UTF16.CodeUnit) in unit == 0x20 || unit == 0x09 }
            return ranges.compactMap { range in
                var lower = range.lowerBound
                var upper = range.upperBound
                while lower < upper, isSpace(units[lower]) { lower += 1 }
                while upper > lower, isSpace(units[upper - 1]) { upper -= 1 }
                return lower < upper ? lower..<upper : nil
            }
        }

        /// The marker at a line of the change in the result, `nil` while the result keeps the base there.
        ///
        /// - Parameter offset: The line's index in `resultRange`.
        /// - Returns: Merged for a join, changed in place of a base line, added past the base lines.
        fileprivate func resultMarker(line offset: Int) -> ResultMarker? {
            if isMerged { return .merged }
            guard isEdited || leftState == .taken || rightState == .taken else { return nil }
            return offset < base.count ? .changed : .added
        }

        /// Whether Resolve simple joins it: a conflict of different words nobody took, ignored or edited yet.
        fileprivate var isSimple: Bool {
            merged != nil && leftState == .open && rightState == .open && !isEdited
        }

        private var isResolvedBySides: Bool {
            (!kind.changes(.left) || leftState == .ignored) && (!kind.changes(.right) || rightState == .ignored)
        }

        /// Counts a hand edit inside the change; a conflict Resolve simple joined becomes one edited by hand.
        fileprivate mutating func editByHand() {
            isEdited = true
            guard isMerged else { return }
            isMerged = false
            leftState = .open
            rightState = .open
        }

        fileprivate mutating func set(_ state: SideState, _ side: Side) {
            // Both sides of an alike change give the same lines: they move together.
            if kind == .alike || side == .left { leftState = state }
            if kind == .alike || side == .right { rightState = state }
        }
    }

    /// A replacement in the result's lines, for a text view to follow without reloading.
    package struct ResultEdit: Sendable, Hashable {
        /// The lines replaced, in the result before the edit.
        package let lines: Range<Int>
        package let replacement: [String]
    }

    /// Where the lines a step on a strip opens appear, seen from the strip.
    package enum FoldSide: Sendable, Hashable {
        case above
        case below
    }

    /// A run of unchanged lines folded into a strip, its lines in each column.
    package struct Fold: Sendable, Hashable {
        /// The run: 0 before the first change, `changes.count` after the last.
        package let gap: Int
        package let left: Range<Int>
        package let result: Range<Int>
        package let right: Range<Int>
        /// Sides lines can open on: the runs at the ends of the file have a change on one side only.
        package let sides: [FoldSide]

        /// The number of lines the strip hides.
        package var count: Int { left.count }

        /// Sides a step can open on; none when one step would open the whole strip anyway.
        package var steps: [FoldSide] { count > UnchangedFold.step ? sides : [] }
    }

    /// Unchanged lines kept next to each change when the rest of a run is folded.
    package static let foldContext = 4
    /// The fewest lines worth folding: a strip in place of one or two lines saves nothing.
    static let fewestFolded = 3

    package let base: [String]
    package let left: [String]
    package let right: [String]
    package private(set) var result: [String]
    package private(set) var changes: [Change]
    /// The conflict the arrows ↑ ↓ stand on: one still unresolved, `nil` when none is.
    package private(set) var currentConflict: Int?
    /// Whether runs of unchanged lines fold into strips; switching it unfolds every strip opened.
    package var isCollapsed = true {
        didSet {
            expandedGaps = []
            stepsOpened = [:]
        }
    }
    /// Runs opened whole by a click on their strip while collapsed.
    package private(set) var expandedGaps: Set<Int> = []
    /// Lines steps opened from each end of a run, by the run.
    private var stepsOpened: [Int: OpenedLines] = [:]

    /// Starts the result as the base, every change untouched.
    package init(base: [String], left: [String], right: [String]) {
        self.base = base
        self.left = left
        self.right = right
        result = base
        changes = ThreeWayMerge(base: base, mine: left, theirs: right).changes.map { difference in
            let kind: Kind =
                switch difference.origin {
                case .mine: .oneSide(.left)
                case .theirs: .oneSide(.right)
                case .both: difference.isSameEdit ? .alike : .conflict
                }
            let baseRange = Self.span(difference.baseStart, difference.base.count)
            return Change(
                kind: kind,
                base: difference.base,
                left: difference.mine,
                right: difference.theirs,
                merged: kind.isConflict
                    ? WordMerge.merge(base: difference.base, left: difference.mine, right: difference.theirs) : nil,
                baseRange: baseRange,
                leftRange: Self.span(difference.mineStart, difference.mine.count),
                rightRange: Self.span(difference.theirsStart, difference.theirs.count),
                resultRange: baseRange
            )
        }
        currentConflict = openConflicts.first
    }

    /// Starts the result as the base, from texts that break lines with line feeds.
    ///
    /// - Parameters:
    ///   - base: The version both sides grew from.
    ///   - left: The left version.
    ///   - right: The right version.
    ///   - takingNonConflicting: Whether the changes only one side made are taken at once, so only the conflicts
    ///     wait.
    package init(base: String, left: String, right: String, takingNonConflicting: Bool) {
        self.init(base: Self.lines(base), left: Self.lines(left), right: Self.lines(right))
        if takingNonConflicting { applyNonConflicting(.both) }
    }

    /// The result as one text, lines joined by line feeds.
    package var resultText: String { result.joined(separator: "\n") }

    // MARK: - Taking sides

    /// Takes a side's lines of a change into the result (`»` / `«`); in a conflict whose other side is
    /// taken, they go after it.
    ///
    /// A conflict whose other side only deleted the lines is resolved at once: that side has nothing to add.
    ///
    /// - Parameters:
    ///   - side: The side to take.
    ///   - index: The change.
    /// - Returns: The edit made to the result, `nil` when the side cannot be taken there.
    @discardableResult
    package mutating func apply(_ side: Side, at index: Int) -> ResultEdit? {
        guard changes.indices.contains(index), changes[index].kind.changes(side),
            changes[index].state(of: side) != .taken
        else { return nil }
        let change = changes[index]
        let edit =
            change.takeAppends(side)
            ? ResultEdit(
                lines: change.resultRange.upperBound..<change.resultRange.upperBound,
                replacement: change.lines(of: side)
            )
            : ResultEdit(lines: change.resultRange, replacement: change.lines(of: side))
        replace(edit, in: index)
        if !change.takeAppends(side) {
            changes[index].firstTaken = side
            changes[index].isEdited = false
        }
        changes[index].set(.taken, side)
        if change.kind.isConflict, change.lines(of: side.other).isEmpty, change.state(of: side.other) == .open {
            changes[index].set(.ignored, side.other)
        }
        settleCurrent()
        return edit
    }

    /// Declines a side's lines of a change (`×`): the result keeps what it has there.
    package mutating func ignore(_ side: Side, at index: Int) {
        guard changes.indices.contains(index), changes[index].canIgnore(side) else { return }
        changes[index].set(.ignored, side)
        settleCurrent()
    }

    /// Takes every untouched non-conflicting change of the sides.
    ///
    /// The toolbar's » Left, »« All and « Right; only conflicts stay.
    ///
    /// - Parameter sides: The sides whose changes to take.
    /// - Returns: The edits made to the result, in order, each on the result left by the one before.
    @discardableResult
    package mutating func applyNonConflicting(_ sides: Sides) -> [ResultEdit] {
        var edits: [ResultEdit] = []
        for index in changes.indices {
            guard let side = nonConflictingSide(of: changes[index], from: sides),
                let edit = apply(side, at: index)
            else { continue }
            edits.append(edit)
        }
        return edits
    }

    /// The untouched non-conflicting changes a bulk operation would take from the side.
    package func openNonConflicting(_ side: Side) -> Int {
        changes.count { nonConflictingSide(of: $0, from: side == .left ? .left : .right) != nil }
    }

    /// Makes the result the whole of one side (Accept Left / Accept Right): its changes taken, the
    /// other side's ignored, hand edits dropped.
    ///
    /// - Parameter side: The side the result becomes.
    /// - Returns: The edit made to the result: all of it replaced.
    @discardableResult
    package mutating func acceptWhole(_ side: Side) -> ResultEdit {
        let edit = ResultEdit(lines: 0..<result.count, replacement: side == .left ? left : right)
        result = edit.replacement
        for index in changes.indices {
            var change = changes[index]
            change.leftState = change.kind.changes(.left) ? (side == .left ? .taken : .ignored) : .open
            change.rightState = change.kind.changes(.right) ? (side == .right ? .taken : .ignored) : .open
            if change.kind == .alike { change.set(.taken, side) }
            change.firstTaken = change.kind.changes(side) ? side : nil
            change.isEdited = false
            change.isMerged = false
            change.resultRange = change.range(of: side)
            changes[index] = change
        }
        settleCurrent()
        return edit
    }

    /// Joins every untouched conflict whose sides changed different words (Resolve simple): both edits go
    /// into the result, and the conflict counts as resolved by both sides.
    ///
    /// - Returns: The edits made to the result, in order, each on the result left by the one before.
    @discardableResult
    package mutating func resolveSimple() -> [ResultEdit] {
        var edits: [ResultEdit] = []
        for index in changes.indices {
            guard changes[index].isSimple, let merged = changes[index].merged else { continue }
            let edit = ResultEdit(lines: changes[index].resultRange, replacement: merged)
            replace(edit, in: index)
            changes[index].leftState = .taken
            changes[index].rightState = .taken
            changes[index].firstTaken = nil
            changes[index].isMerged = true
            edits.append(edit)
        }
        settleCurrent()
        return edits
    }

    /// Returns a conflict Resolve simple joined to how it was (`×`): the base in the result, both sides waiting.
    ///
    /// - Parameter index: The change.
    /// - Returns: The edit made to the result, `nil` when the change is not one Resolve simple joined.
    @discardableResult
    package mutating func undoMerge(at index: Int) -> ResultEdit? {
        guard changes.indices.contains(index), changes[index].isMerged else { return nil }
        let edit = ResultEdit(lines: changes[index].resultRange, replacement: changes[index].base)
        replace(edit, in: index)
        changes[index].leftState = .open
        changes[index].rightState = .open
        changes[index].isMerged = false
        changes[index].isEdited = false
        settleCurrent()
        return edit
    }

    // MARK: - Editing the result

    /// Follows a hand edit of the result's text: changes it touches count as edited, the ones after it move.
    ///
    /// - Parameters:
    ///   - range: The replaced characters, as UTF-16 offsets in ``resultText``.
    ///   - text: The text put in their place.
    /// - Returns: The same edit in whole lines.
    @discardableResult
    package mutating func editResult(utf16 range: Range<Int>, with text: String) -> ResultEdit {
        guard !result.isEmpty else {
            let edit = ResultEdit(lines: 0..<0, replacement: text.isEmpty ? [] : Self.lines(text))
            editResult(lines: edit.lines, with: edit.replacement)
            return edit
        }
        var starts = [0]
        for line in result.dropLast() { starts.append(starts[starts.count - 1] + line.utf16.count + 1) }
        func line(at offset: Int) -> Int { (starts.lastIndex { $0 <= offset }) ?? 0 }
        let first = line(at: range.lowerBound)
        let last = line(at: range.upperBound)
        let head = result[first].utf16.prefix(max(0, range.lowerBound - starts[first]))
        let tail = result[last].utf16.dropFirst(max(0, range.upperBound - starts[last]))
        let joined = String(decoding: head, as: UTF16.self) + text + String(decoding: tail, as: UTF16.self)
        let edit = ResultEdit(lines: first..<(last + 1), replacement: Self.lines(joined))
        editResult(lines: edit.lines, with: edit.replacement)
        return edit
    }

    /// Follows a hand edit of the result's lines: changes it touches count as edited, the ones after it move.
    ///
    /// A conflict Resolve simple joined becomes one edited by hand, its sides waiting again.
    ///
    /// - Parameters:
    ///   - range: The replaced lines.
    ///   - replacement: The lines put in their place.
    package mutating func editResult(lines range: Range<Int>, with replacement: [String]) {
        let range = range.clamped(to: 0..<result.count)
        result.replaceSubrange(range, with: replacement)
        let delta = replacement.count - range.count
        var floor = 0
        for index in changes.indices {
            let (moved, touched) = Self.move(changes[index].resultRange, around: range, by: delta)
            // A change the edit spans gets its lines; the next one starts after them.
            let lower = min(max(moved.lowerBound, floor), result.count)
            let upper = min(max(moved.upperBound, lower), result.count)
            changes[index].resultRange = lower..<upper
            if touched { changes[index].editByHand() }
            floor = upper
        }
        settleCurrent()
    }

    /// The marker of each result line, `nil` where it keeps the base.
    ///
    /// A change marks its lines once a side is taken, it is joined or it is edited by hand; a hand edit
    /// between changes marks the lines it made, found by matching the run against the base.
    package var resultMarkers: [ResultMarker?] {
        var markers = [ResultMarker?](repeating: nil, count: result.count)
        for change in changes {
            for (offset, line) in change.resultRange.enumerated() { markers[line] = change.resultMarker(line: offset) }
        }
        for gap in 0...changes.count {
            let lines = gapLines(gap)
            let run = Array(result[lines.result])
            let original = Array(base[lines.base])
            guard run != original else { continue }
            let kept = Set(LineDiff.matches(original, run).map(\.b))
            for offset in run.indices where !kept.contains(offset) {
                markers[lines.result.lowerBound + offset] = .changed
            }
        }
        return markers
    }

    // MARK: - Counting

    /// The number of unresolved changes, conflicts included.
    package var openChangeCount: Int { changes.count { !$0.isResolved } }

    /// The number of unresolved conflicts.
    package var openConflictCount: Int { openConflicts.count }

    /// The number of conflicts Resolve simple would join: it is enabled while there is one.
    package var simpleConflictCount: Int { changes.count { $0.isSimple } }

    /// Whether Apply asks first: a conflict unresolved, or a non-conflicting change neither taken nor ignored.
    package var hasUnaccepted: Bool { openChangeCount > 0 }

    /// The counter at the right of the toolbar: `5 changes · 2 conflicts`, `2 conflicts left`, `All changes resolved`.
    package var summary: String {
        let open = openChangeCount
        let conflicts = openConflictCount
        guard open > 0 else { return "All changes resolved" }
        if open == changes.count {
            return plural(changes.count, "change", "changes") + " · "
                + plural(changes.count { $0.kind.isConflict }, "conflict", "conflicts")
        }
        if open == conflicts { return plural(conflicts, "conflict", "conflicts") + " left" }
        return plural(open, "change", "changes") + " left"
            + (conflicts > 0 ? " · " + plural(conflicts, "conflict", "conflicts") : "")
    }

    /// The title of the question Apply asks, `nil` when every change is resolved.
    package var applyQuestion: String? {
        let conflicts = openConflictCount
        if conflicts > 0 {
            return "Apply with " + plural(conflicts, "unresolved conflict", "unresolved conflicts") + "?"
        }
        let open = openChangeCount
        return open > 0 ? "Apply with " + plural(open, "change", "changes") + " not applied?" : nil
    }

    // MARK: - Moving between conflicts

    /// Moves to the next unresolved conflict, from the last to the first (↓).
    package mutating func moveToNextConflict() {
        let open = openConflicts
        if let current = currentConflict, let next = open.first(where: { $0 > current }) {
            currentConflict = next
        } else {
            currentConflict = open.first
        }
    }

    /// Moves to the previous unresolved conflict, from the first to the last (↑).
    package mutating func moveToPreviousConflict() {
        let open = openConflicts
        if let current = currentConflict, let previous = open.last(where: { $0 < current }) {
            currentConflict = previous
        } else {
            currentConflict = open.last
        }
    }

    /// Where the current conflict's lines start in ``resultText``, in UTF-16 units; `nil` with no current conflict.
    package var currentConflictOffset: Int? {
        guard let index = currentConflict else { return nil }
        return result.prefix(changes[index].resultRange.lowerBound).reduce(0) { $0 + $1.utf16.count + 1 }
    }

    // MARK: - Folding

    /// The runs of unchanged lines folded into strips; none while not collapsed.
    ///
    /// ``foldContext`` lines next to each change stay, and the lines steps opened; a run edited in the result
    /// does not fold.
    package var folds: [Fold] {
        guard isCollapsed else { return [] }
        return (0...changes.count).compactMap { gap in
            guard !expandedGaps.contains(gap) else { return nil }
            let lines = gapLines(gap)
            guard result[lines.result] == base[lines.base] else { return nil }
            let top = gap == 0 ? 0 : Self.foldContext
            let end = gap == changes.count ? 0 : Self.foldContext
            guard lines.base.count - top - end >= Self.fewestFolded else { return nil }
            // What steps leave folds even when it is fewer lines than a strip is worth, as in Review.
            let opened = stepsOpened[gap] ?? OpenedLines()
            let above = top + opened.above
            let below = end + opened.below
            guard lines.base.count - above - below > 0 else { return nil }
            func inner(_ run: Range<Int>) -> Range<Int> { (run.lowerBound + above)..<(run.upperBound - below) }
            let sides: [FoldSide] = gap == changes.count ? [.above] : gap == 0 ? [.below] : [.above, .below]
            return Fold(
                gap: gap,
                left: inner(lines.left),
                result: inner(lines.result),
                right: inner(lines.right),
                sides: sides
            )
        }
    }

    /// Opens one strip whole (a click on its words).
    package mutating func expand(gap: Int) {
        expandedGaps.insert(gap)
    }

    /// Opens a step of a strip's lines (a click beside its words), or the whole strip when it has no steps.
    ///
    /// - Parameters:
    ///   - gap: ``Fold/gap`` of the strip.
    ///   - side: Where the lines open; a side the strip has no lines for gives way to the side it has.
    package mutating func expand(gap: Int, side: FoldSide) {
        guard let fold = folds.first(where: { $0.gap == gap }) else { return }
        guard !fold.steps.isEmpty else {
            expand(gap: gap)
            return
        }
        var opened = stepsOpened[gap] ?? OpenedLines()
        switch fold.sides.contains(side) ? side : fold.sides.first ?? side {
        case .above: opened.above += UnchangedFold.step
        case .below: opened.below += UnchangedFold.step
        }
        stepsOpened[gap] = opened
    }

    // MARK: - Private

    private var openConflicts: [Int] {
        changes.indices.filter { changes[$0].kind.isConflict && !changes[$0].isResolved }
    }

    /// The side a bulk operation takes a change from, `nil` when it leaves the change alone.
    private func nonConflictingSide(of change: Change, from sides: Sides) -> Side? {
        guard !change.kind.isConflict, !change.isResolved else { return nil }
        switch change.kind {
        case .oneSide(let side): return sides.include(side) ? side : nil
        case .alike: return sides == .right ? .right : .left
        case .conflict: return nil
        }
    }

    /// Replaces lines of the result inside one change's lines; the changes after it move.
    private mutating func replace(_ edit: ResultEdit, in index: Int) {
        result.replaceSubrange(edit.lines, with: edit.replacement)
        let delta = edit.replacement.count - edit.lines.count
        let range = changes[index].resultRange
        changes[index].resultRange = range.lowerBound..<(range.upperBound + delta)
        for later in changes.indices where later > index {
            let moved = changes[later].resultRange
            changes[later].resultRange = (moved.lowerBound + delta)..<(moved.upperBound + delta)
        }
    }

    /// Keeps the current conflict on an unresolved one: once it is resolved, the next one takes its place.
    private mutating func settleCurrent() {
        let open = openConflicts
        guard let current = currentConflict, !open.contains(current) else {
            if currentConflict == nil { currentConflict = open.first }
            return
        }
        currentConflict = open.first { $0 > current } ?? open.first
    }

    /// Lines opened from each end of a run.
    private struct OpenedLines: Hashable {
        var above = 0
        var below = 0
    }

    /// The lines of an unchanged run in each column.
    private struct GapLines {
        var base: Range<Int>
        var left: Range<Int>
        var result: Range<Int>
        var right: Range<Int>
    }

    private func gapLines(_ gap: Int) -> GapLines {
        let before = gap > 0 ? changes[gap - 1] : nil
        let after = gap < changes.count ? changes[gap] : nil
        func run(_ end: (Change) -> Range<Int>, _ count: Int) -> Range<Int> {
            let lower = before.map { end($0).upperBound } ?? 0
            return lower..<max(lower, after.map { end($0).lowerBound } ?? count)
        }
        return GapLines(
            base: run(\.baseRange, base.count),
            left: run(\.leftRange, left.count),
            result: run(\.resultRange, result.count),
            right: run(\.rightRange, right.count)
        )
    }

    /// Where a change's lines land after an edit of the lines around them, and whether the edit touched them.
    private static func move(_ span: Range<Int>, around edit: Range<Int>, by delta: Int) -> (Range<Int>, Bool) {
        if edit.lowerBound < span.upperBound, edit.upperBound > span.lowerBound {
            let lower = min(span.lowerBound, edit.lowerBound)
            return (lower..<(max(span.upperBound, edit.upperBound) + delta), true)
        }
        if span.upperBound <= edit.lowerBound { return (span, false) }
        return ((span.lowerBound + delta)..<(span.upperBound + delta), false)
    }

    private static func span(_ oneBasedStart: Int, _ count: Int) -> Range<Int> {
        (oneBasedStart - 1)..<(oneBasedStart - 1 + count)
    }

    private static func lines(_ text: String) -> [String] {
        text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }
}
