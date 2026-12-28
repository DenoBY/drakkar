extension Hunk {
    package init(note: String) {
        self.init(oldStart: 0, oldCount: 0, newStart: 0, newCount: 0, header: note, lines: [])
    }
}

// Edits before they are made, for the user to approve: nothing is cut, and what a font shows as nothing is seen.
extension EditPatch {
    package struct Replacement: Sendable, Hashable {
        package var old: String
        package var new: String
        package var isEverywhere: Bool

        package init(old: String, new: String, isEverywhere: Bool = false) {
            self.old = old
            self.new = new
            self.isEverywhere = isEverywhere
        }
    }

    private static let contextLines = 3
    /// One short text in place of many could grow a file without bound.
    private static let resultBytes = 8 * 1024 * 1024

    /// The diff of a file's `content` once `replacements` are made in it, one after another.
    ///
    /// `nil` when one of them names no text of the file, or names it in several places without meaning them all.
    package init?(replacing replacements: [Replacement], in content: String) {
        var text = Array(content.utf8)
        var changes: [TextChange] = []
        for replacement in replacements {
            let (old, new) = (Array(replacement.old.utf8), Array(replacement.new.utf8))
            let places = old.isEmpty ? (text.isEmpty ? [0..<0] : []) : text.ranges(of: old)
            guard places.count == 1 || (replacement.isEverywhere && !places.isEmpty),
                text.count + places.count * (new.count - old.count) <= Self.resultBytes
            else { return nil }
            let edits = TextChange.replacing(places, withLength: new.count)
            changes = TextChange.composed(changes, then: edits)
            text = Self.replacing(places, in: text, with: new)
        }
        let (before, after) = (TextLines(Array(content.utf8)), TextLines(text))
        self.init(from: before, to: after, changed: before.spans(of: changes, in: after), context: Self.contextLines)
    }

    /// The diff of `replacements` in a file that is not read: their own texts, without line numbers, and `everywhere`
    /// over one made wherever its text stands, which says what is done though both texts are the same or empty.
    package init(unplaced replacements: [Replacement], everywhere: String) {
        self.init([])
        for replacement in replacements {
            let old = TextLines(Array(replacement.old.utf8), isPart: true)
            let new = TextLines(Array(replacement.new.utf8), isPart: true)
            var part = EditPatch(from: old, to: new, changed: [old.all(to: new)], context: old.count)
            part.dropNumbers()
            if replacement.isEverywhere {
                if part.hunks.isEmpty { part.hunks = [Hunk(note: everywhere)] }
                for index in part.hunks.indices { part.hunks[index].header = everywhere }
            }
            hunks += part.hunks
            additions += part.additions
            deletions += part.deletions
        }
    }

    package init(writing content: String, over old: String?) {
        let (before, after) = (TextLines(Array((old ?? "").utf8)), TextLines(Array(content.utf8)))
        self.init(from: before, to: after, changed: [before.all(to: after)], context: Self.contextLines)
    }

    /// The diff of one file as hunks without a file header; `nil` when any line of it is not understood.
    package init?(wholeUnified diff: String) {
        self.init([])
        var rest = diff.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)[...]
        if rest.last?.isEmpty == true { rest.removeLast() }
        while let head = rest.popFirst() {
            guard var hunk = Self.hunk(headed: String(Substring(head))) else { return nil }
            var (old, new) = (hunk.oldStart, hunk.newStart)
            let ends = (old: old + hunk.oldCount, new: new + hunk.newCount)
            while old < ends.old || new < ends.new {
                guard let line = rest.popFirst(), let kind = Self.kind(ofSign: line.first) else { return nil }
                let endsWithoutLineBreak = rest.first?.first == UInt8(ascii: "\\")
                if endsWithoutLineBreak { rest.removeFirst() }
                let text = line.last == UInt8(ascii: "\r") ? line.dropLast() : line
                hunk.lines.append(
                    DiffLine(
                        kind: kind,
                        text: VisibleText.of(String(Substring(text.dropFirst()))),
                        oldNumber: kind == .added ? nil : old,
                        newNumber: kind == .removed ? nil : new,
                        endsWithoutLineBreak: endsWithoutLineBreak
                    )
                )
                if kind == .added { additions += 1 } else { old += 1 }
                if kind == .removed { deletions += 1 } else { new += 1 }
            }
            guard old == ends.old, new == ends.new else { return nil }
            hunks.append(hunk)
        }
    }

    private static func kind(ofSign sign: UInt8?) -> DiffLine.Kind? {
        switch sign {
        case UInt8(ascii: " "): .context
        case UInt8(ascii: "+"): .added
        case UInt8(ascii: "-"): .removed
        default: nil
        }
    }

    private static func hunk(headed head: String) -> Hunk? {
        // Nine digits: the sums of longer numbers could overflow.
        let form = /@@ -(\d{1,9})(?:,(\d{1,9}))? \+(\d{1,9})(?:,(\d{1,9}))? @@ ?(.*)/
        guard let match = head.wholeMatch(of: form), let old = Int(match.1), let new = Int(match.3) else { return nil }
        return Hunk(
            oldStart: old,
            oldCount: match.2.flatMap { Int($0) } ?? 1,
            newStart: new,
            newCount: match.4.flatMap { Int($0) } ?? 1,
            header: VisibleText.of(String(match.5)),
            lines: []
        )
    }

    private mutating func dropNumbers() {
        for hunk in hunks.indices {
            (hunks[hunk].oldStart, hunks[hunk].newStart) = (0, 0)
            for line in hunks[hunk].lines.indices {
                hunks[hunk].lines[line].oldNumber = nil
                hunks[hunk].lines[line].newNumber = nil
            }
        }
    }

    private static func replacing(_ places: [Range<Int>], in text: [UInt8], with new: [UInt8]) -> [UInt8] {
        var result: [UInt8] = []
        var copied = 0
        for place in places {
            result += text[copied..<place.lowerBound]
            result += new
            copied = place.upperBound
        }
        return result + text[copied...]
    }

    private init(from old: TextLines, to new: TextLines, changed spans: [TextChange], context: Int) {
        self.init([])
        let changes = spans.flatMap { old.changes(in: $0, to: new) }
        additions = changes.reduce(0) { $0 + $1.new.count }
        deletions = changes.reduce(0) { $0 + $1.old.count }
        var rest = changes[...]
        while let first = rest.popFirst() {
            var group = [first]
            while let next = rest.first, let last = group.last,
                next.old.lowerBound - last.old.upperBound <= context * 2
            {
                group.append(next)
                rest.removeFirst()
            }
            hunks.append(Self.hunk(of: group, from: old, to: new, context: context))
        }
    }

    private static func hunk(
        of changes: [TextChange],
        from old: TextLines,
        to new: TextLines,
        context: Int
    ) -> Hunk {
        let (first, last) = (changes[0], changes[changes.count - 1])
        let before = min(context, first.old.lowerBound)
        let after = min(context, old.count - last.old.upperBound)
        var lines: [DiffLine] = []
        var (oldLine, newLine) = (first.old.lowerBound - before, first.new.lowerBound - before)
        let (oldStart, newStart) = (oldLine, newLine)
        func keep(until end: Int) {
            while oldLine < end {
                lines.append(old.line(oldLine, .context, oldNumber: oldLine + 1, newNumber: newLine + 1))
                (oldLine, newLine) = (oldLine + 1, newLine + 1)
            }
        }
        for change in changes {
            keep(until: change.old.lowerBound)
            lines += change.old.map { old.line($0, .removed, oldNumber: $0 + 1) }
            lines += change.new.map { new.line($0, .added, newNumber: $0 + 1) }
            (oldLine, newLine) = (change.old.upperBound, change.new.upperBound)
        }
        keep(until: oldLine + after)
        // As git numbers them: a side without lines starts at the line before it.
        return Hunk(
            oldStart: oldLine == oldStart ? oldStart : oldStart + 1,
            oldCount: oldLine - oldStart,
            newStart: newLine == newStart ? newStart : newStart + 1,
            newCount: newLine - newStart,
            header: "",
            lines: lines
        )
    }
}
