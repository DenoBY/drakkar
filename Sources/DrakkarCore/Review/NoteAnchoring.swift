extension DiffDocument {
    /// How far from where a note is expected a line with its code is still taken for it: farther, the
    /// same text is other code, as with `}` or `return`.
    package static let anchorWindow = 100

    /// Returns the notes of this document's file, each on the code it was written on.
    ///
    /// A note whose line still holds its code stays. Otherwise its line is followed through the edit when
    /// the lines before it are known: unchanged code moved by lines written above it keeps its note. Then
    /// the note takes the nearest line with its code within ``anchorWindow``, of the lines written since
    /// when the lines before are known; a range looks for all its picked rows of the new file at the same
    /// distances, a note on a removed line among the removed lines. It never moves under a row another
    /// note shows under: the diff would show one of the two. A note whose code is not found, an empty
    /// line's or a range's too, is kept and marked outdated under the line its row became, or the nearest
    /// free line when that one is gone or taken, or its own row when the file has no line left; once its
    /// code is back it is current again. A range note without its picked rows is looked for by the rows
    /// of its block, read as consecutive lines.
    ///
    /// - Parameters:
    ///   - notes: Notes on this document's file, in the order they were written.
    ///   - previousLines: The file's lines the notes were last placed on, when known.
    /// - Returns: The notes in the same order, each under its own row; as they are when the new file's
    ///   lines are unknown.
    package func anchor(_ notes: [LineNote], previousLines: [String]? = nil) -> [LineNote] {
        guard let newFileLines else { return notes }
        var anchored = notes
        var taken: Set<DiffLineID> = []
        var moving: [Int] = []
        for index in notes.indices {
            let note = notes[index]
            if note.note.isRange, Self.pickedRows(of: note) == nil {
                taken.insert(note.rowID)
            } else if let settled = inPlace(note) {
                anchored[index] = settled
                taken.insert(settled.rowID)
            } else {
                moving.append(index)
            }
        }
        guard !moving.isEmpty else { return anchored }
        // Once per file, and only when a note has to be looked for.
        let map = previousLines.flatMap { LineMap(from: $0, to: newFileLines) }
        var lost: [Int] = []
        for index in moving {
            guard let moved = moved(notes[index], through: map, avoiding: taken) else {
                lost.append(index)
                continue
            }
            anchored[index] = moved
            taken.insert(moved.rowID)
        }
        for index in lost {
            let note = outdated(notes[index], through: map, avoiding: taken)
            taken.insert(note.rowID)
            anchored[index] = note
        }
        return anchored
    }

    /// The note marked outdated, under the line its row became, or the nearest free line when that one is
    /// gone or taken, or a row of its own when the file has no line left.
    private func outdated(_ note: LineNote, through map: LineMap?, avoiding taken: Set<DiffLineID>) -> LineNote {
        var outdated = note
        outdated.isOutdated = true
        if let map, !note.onRemovedLine { outdated.show(under: .new(map.line(note.rowLine))) }
        guard text(of: outdated.rowID) == nil || taken.contains(outdated.rowID) else { return outdated }
        if let free = nearestLine(to: outdated.rowID, excluding: taken) {
            outdated.show(under: free)
            return outdated
        }
        // No line left to show under: each keeps a row of its own, so none hides another.
        var row = note.rowID
        while taken.contains(row) { row = row.next }
        outdated.show(under: row)
        return outdated
    }

    /// The note current on its own line, `nil` when that line no longer holds its code.
    private func inPlace(_ note: LineNote) -> LineNote? {
        if note.note.isRange, let rows = Self.pickedRows(of: note) {
            let start = rows.contains { $0.kind != .removed } ? note.note.line : note.rowLine
            return placed(note, rows: rows, at: start, from: note.rowLine)
        }
        let line: DiffLineID = note.note.isOnRemovedLine ? .old(note.note.line) : .new(note.note.line)
        guard text(of: line) == note.note.code else { return nil }
        var current = note
        current.show(under: line)
        current.isOutdated = false
        return current
    }

    /// The note moved to where its code reads again with a free row, `nil` when there is none.
    private func moved(_ note: LineNote, through map: LineMap?, avoiding taken: Set<DiffLineID>) -> LineNote? {
        if note.note.isRange, let rows = Self.pickedRows(of: note) {
            let starts: [Int]
            var origin = note.note.line
            if let first = rows.first(where: { $0.kind != .removed }) {
                let offset = first.line - Self.firstLine(of: rows)
                if let map { origin = map.line(note.note.line) }
                let found = lines(withText: first.text, removed: false).map(\.number).map { $0 - offset }
                starts = [origin] + Self.nearby(found, to: origin)
            } else if let last = rows.last {
                origin = note.rowLine
                starts = Self.nearby(lines(withText: last.text, removed: true).map(\.number), to: origin)
            } else {
                return nil
            }
            for start in starts {
                guard let placed = placed(note, rows: rows, at: start, from: note.rowLine),
                    !taken.contains(placed.rowID)
                else { continue }
                return placed
            }
            return nil
        }
        let removed = note.note.isOnRemovedLine
        let code = note.note.code
        var candidates: [Int]
        if !removed, let map {
            let mapped = map.line(note.note.line)
            // Only lines written since can be the code moved: one that was there before is other code.
            let written = lines(withText: code, removed: false).map(\.number).filter(map.isWritten)
            candidates = (text(of: .new(mapped)) == code ? [mapped] : []) + Self.nearby(written, to: mapped)
        } else {
            candidates = Self.nearby(lines(withText: code, removed: removed).map(\.number), to: note.note.line)
        }
        guard let line = candidates.first(where: { !taken.contains(removed ? .old($0) : .new($0)) }) else {
            return nil
        }
        var moved = note
        moved.note.line = line
        moved.show(under: removed ? .old(line) : .new(line))
        moved.isOutdated = false
        return moved
    }

    /// Places a range note with its rows at `start`.
    ///
    /// - Parameters:
    ///   - note: A note on a range.
    ///   - rows: Its picked rows.
    ///   - start: The new-file line of its first row; for rows all removed, the old line of the last one.
    ///   - rowLine: The row it shows under now, kept when it is a removed row still there.
    /// - Returns: The note on its rows there, current; `nil` when they do not read there as picked.
    private func placed(_ note: LineNote, rows: [DiffExcerpt.Row], at start: Int, from rowLine: Int) -> LineNote? {
        let first = Self.firstLine(of: rows)
        let kept = rows.filter { $0.kind != .removed }
        var placed = note
        placed.isOutdated = false
        guard !kept.isEmpty else {
            // Only removed rows: they are consecutive lines of the old file ending at `start`.
            let removed = rows.map(\.text)
            let top = start - removed.count + 1
            guard top >= 1, removed.indices.allSatisfy({ text(of: .old(top + $0)) == removed[$0] }) else { return nil }
            let anchors = diff.cutAnchors
            let span = (note.note.endLine ?? note.note.line) - note.note.line
            placed.note.line = anchors[top] ?? note.note.line
            placed.note.endLine = placed.note.line + span
            placed.show(under: .old(start))
            return placed
        }
        guard kept.allSatisfy({ text(of: .new(start + $0.line - first)) == $0.text }) else { return nil }
        let span = (note.note.endLine ?? note.note.line) - note.note.line
        placed.note.line = start
        placed.note.endLine = start + span
        placed.show(under: row(of: rows, at: start, from: rowLine))
        return placed
    }

    /// The row a range note at `start` shows under: its last picked row, a removed one where its text is
    /// still removed nearest `rowLine`, else the last picked row of the new file.
    private func row(of rows: [DiffExcerpt.Row], at start: Int, from rowLine: Int) -> DiffLineID {
        let first = Self.firstLine(of: rows)
        if let last = rows.last, last.kind == .removed {
            if text(of: .old(rowLine)) == last.text { return .old(rowLine) }
            let found = lines(withText: last.text, removed: true).map(\.number)
            if let nearest = Self.nearby(found, to: rowLine).first { return .old(nearest) }
        }
        let lastKept = rows.last { $0.kind != .removed }
        return .new(start + (lastKept?.line ?? first) - first)
    }

    /// The picked rows of a range note: kept with it, or read from its block as consecutive lines from its
    /// first line, a removed row standing for the line after it; `nil` for a one-line note or no block.
    static func pickedRows(of note: LineNote) -> [DiffExcerpt.Row]? {
        guard note.note.isRange else { return nil }
        if let rows = note.rows { return rows }
        guard let block = note.note.block else { return nil }
        var lines = block.components(separatedBy: "\n")
        guard lines.count >= 2, let opening = lines.first, opening.hasPrefix("```") else { return nil }
        let isDiff = opening.drop { $0 == "`" } == "diff"
        lines = Array(lines.dropFirst().dropLast())
        var next = note.note.line
        var rows: [DiffExcerpt.Row] = []
        for line in lines {
            var kind = DiffLine.Kind.context
            var text = line
            if isDiff, let marker = line.first {
                kind = marker == "+" ? .added : marker == "-" ? .removed : .context
                text = String(line.dropFirst())
            }
            rows.append(DiffExcerpt.Row(kind: kind, text: text, line: next))
            if kind != .removed { next += 1 }
        }
        return rows.isEmpty ? nil : rows
    }

    /// The new-file line the first picked row stands for: the range's first line when it was written.
    private static func firstLine(of rows: [DiffExcerpt.Row]) -> Int {
        rows.map(\.line).min() ?? 1
    }

    /// The numbers, nearest `origin` first; of two as near, the upper.
    private static func nearestFirst(_ numbers: [Int], to origin: Int) -> [Int] {
        numbers.sorted { (abs($0 - origin), $0) < (abs($1 - origin), $1) }
    }

    /// The numbers within ``anchorWindow`` of `origin`, nearest first.
    private static func nearby(_ numbers: [Int], to origin: Int) -> [Int] {
        nearestFirst(numbers.filter { abs($0 - origin) <= anchorWindow }, to: origin)
    }
}

extension LineNote {
    /// Puts the note under `line` without moving what it is on.
    fileprivate mutating func show(under line: DiffLineID) {
        switch line {
        case .old(let number): (rowLine, onRemovedLine) = (number, true)
        case .new(let number): (rowLine, onRemovedLine) = (number, false)
        }
    }
}

extension DiffLineID {
    /// The line number on its side.
    fileprivate var number: Int {
        switch self {
        case .old(let number), .new(let number): number
        }
    }

    /// The line after this one on its side.
    fileprivate var next: DiffLineID {
        switch self {
        case .old(let number): .old(number + 1)
        case .new(let number): .new(number + 1)
        }
    }
}

/// Where the lines of a file went when it changed, from one diff of its lines before and after.
struct LineMap {
    private let opcodes: [SequenceMatcher<String>.Opcode]
    private let oldCount: Int
    private let newCount: Int

    /// Diffs `old` against `new`; `nil` when they are the same lines.
    init?(from old: [String], to new: [String]) {
        guard old != new else { return nil }
        opcodes = SequenceMatcher(old, new).opcodes()
        oldCount = old.count
        newCount = new.count
    }

    /// Where old line `number` is now: the same line where it is unchanged, the line at its place where it
    /// was rewritten, the line after it where it was removed.
    func line(_ number: Int) -> Int {
        let index = number - 1
        for opcode in opcodes where opcode.aRange.contains(index) {
            let offset = index - opcode.aRange.lowerBound
            switch opcode.tag {
            case .equal: return opcode.bRange.lowerBound + offset + 1
            case .replace: return opcode.bRange.lowerBound + min(offset, max(opcode.bRange.count - 1, 0)) + 1
            case .delete, .insert: return opcode.bRange.lowerBound + 1
            }
        }
        // Past the end of the old lines: as far past the end of the new ones.
        return max(1, number - oldCount + newCount)
    }

    /// True when new line `number` was written in the change, not kept from before.
    func isWritten(_ number: Int) -> Bool {
        let index = number - 1
        return opcodes.first { $0.bRange.contains(index) }.map { $0.tag != .equal } ?? true
    }
}
