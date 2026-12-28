/// A stretch of a text and what stands in its place in the next: bytes or lines of both.
struct TextChange: Sendable, Hashable {
    var old: Range<Int>
    var new: Range<Int>

    static func replacing(_ places: [Range<Int>], withLength length: Int) -> [TextChange] {
        var shift = 0
        return places.map { place in
            let start = place.lowerBound + shift
            shift += length - place.count
            return TextChange(old: place, new: start..<(start + length))
        }
    }

    /// The changes from the first text to the last, by those to a text between them and those from it; both in order.
    static func composed(_ first: [TextChange], then second: [TextChange]) -> [TextChange] {
        var result: [TextChange] = []
        var (first, second) = (first[...], second[...])
        // How far a place of the text between is from the same place in the first text and in the last.
        var (toOld, toNew) = (0, 0)
        while let start = [first.first?.new.lowerBound, second.first?.old.lowerBound].compactMap(\.self).min() {
            let (oldStart, newStart) = (start + toOld, start + toNew)
            var end = start
            while true {
                if let change = first.first, change.new.lowerBound <= end {
                    end = max(end, change.new.upperBound)
                    toOld = change.old.upperBound - change.new.upperBound
                    first.removeFirst()
                } else if let change = second.first, change.old.lowerBound <= end {
                    end = max(end, change.old.upperBound)
                    toNew = change.new.upperBound - change.old.upperBound
                    second.removeFirst()
                } else {
                    break
                }
            }
            result.append(TextChange(old: oldStart..<(end + toOld), new: newStart..<(end + toNew)))
        }
        return result
    }
}

struct TextLines: Sendable {
    private struct Line: Hashable {
        var bytes: ArraySlice<UInt8>
        var endsWithoutLineBreak = false
    }

    private var lines: [Line] = []
    private var starts: [Int] = []

    /// The end of a text that is a part of a file's says nothing of the file's last line break.
    init(_ text: [UInt8], isPart: Bool = false) {
        var start = 0
        while start < text.count {
            let end = text[start...].firstIndex(of: UInt8(ascii: "\n"))
            lines.append(Line(bytes: text[start..<(end ?? text.count)], endsWithoutLineBreak: end == nil && !isPart))
            starts.append(start)
            start = end.map { $0 + 1 } ?? text.count
        }
    }

    var count: Int { lines.count }

    func all(to other: TextLines) -> TextChange { TextChange(old: 0..<count, new: 0..<other.count) }

    func line(_ index: Int, _ kind: DiffLine.Kind, oldNumber: Int? = nil, newNumber: Int? = nil) -> DiffLine {
        let line = lines[index]
        let bytes = line.bytes.last == UInt8(ascii: "\r") ? line.bytes.dropLast() : line.bytes
        return DiffLine(
            kind: kind,
            text: VisibleText.of(String(validating: bytes, as: UTF8.self) ?? "\u{FFFD}"),
            oldNumber: oldNumber,
            newNumber: newNumber,
            endsWithoutLineBreak: line.endsWithoutLineBreak
        )
    }

    /// The whole lines that `changes`, in bytes of this text and of `other`, touch; those on one line are one.
    func spans(of changes: [TextChange], in other: TextLines) -> [TextChange] {
        var spans: [TextChange] = []
        for change in changes {
            let span = TextChange(old: touched(by: change.old), new: other.touched(by: change.new))
            if let last = spans.last, span.old.lowerBound < last.old.upperBound {
                spans[spans.count - 1].old = last.old.lowerBound..<span.old.upperBound
                spans[spans.count - 1].new = last.new.lowerBound..<span.new.upperBound
            } else {
                spans.append(span)
            }
        }
        return spans
    }

    /// What follows a change is the same in both texts: with the line the change ends on, both sides end alike.
    private func touched(by bytes: Range<Int>) -> Range<Int> {
        let first = index(of: bytes.lowerBound)
        return first..<max(first, min(index(of: bytes.upperBound) + 1, count))
    }

    /// The line the byte is on, one past the last for the end of a text that ends its last line.
    private func index(of byte: Int) -> Int {
        var (low, high) = (0, starts.count)
        while low < high {
            let middle = (low + high) / 2
            if starts[middle] <= byte { low = middle + 1 } else { high = middle }
        }
        guard low == starts.count, let last = lines.last else { return max(low - 1, 0) }
        return !last.endsWithoutLineBreak && byte > last.bytes.endIndex ? low : low - 1
    }

    /// The least part of `span` that differs, as changes in order.
    func changes(in span: TextChange, to other: TextLines) -> [TextChange] {
        var (old, new) = (lines[span.old], other.lines[span.new])
        while let first = old.first, first == new.first {
            old.removeFirst()
            new.removeFirst()
        }
        while let last = old.last, last == new.last {
            old.removeLast()
            new.removeLast()
        }
        guard !old.isEmpty || !new.isEmpty else { return [] }
        let whole = TextChange(old: old.startIndex..<old.endIndex, new: new.startIndex..<new.endIndex)
        guard !old.isEmpty, !new.isEmpty, old.count + new.count <= Self.comparedLines else { return [whole] }
        return Self.compared(old, new)
    }

    /// The comparison takes time and memory by the square of what differs.
    private static let comparedLines = 1000

    private static func compared(_ old: ArraySlice<Line>, _ new: ArraySlice<Line>) -> [TextChange] {
        var (removed, added) = (Set<Int>(), Set<Int>())
        for change in Array(new).difference(from: Array(old)) {
            switch change {
            case .remove(let offset, _, _): removed.insert(old.startIndex + offset)
            case .insert(let offset, _, _): added.insert(new.startIndex + offset)
            }
        }
        var changes: [TextChange] = []
        var (oldLine, newLine) = (old.startIndex, new.startIndex)
        while oldLine < old.endIndex || newLine < new.endIndex {
            let (oldStart, newStart) = (oldLine, newLine)
            while removed.contains(oldLine) { oldLine += 1 }
            while added.contains(newLine) { newLine += 1 }
            if oldLine == oldStart, newLine == newStart {
                (oldLine, newLine) = (oldLine + 1, newLine + 1)
            } else {
                changes.append(TextChange(old: oldStart..<oldLine, new: newStart..<newLine))
            }
        }
        return changes
    }
}
