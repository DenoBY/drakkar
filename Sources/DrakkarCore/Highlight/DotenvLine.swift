import Foundation

/// Colours a line of a `.env` file as dotenv reads it, not as a shell would.
///
/// A line starting with `#` is a comment. Otherwise `export` before the key is a keyword, the key is
/// a keyword, and everything after the first `=` is the value, one string to the end of the line:
/// `|`, `;`, spaces and `#` in it are text. A `$VAR` or `${VAR}` in a value that is not single-quoted
/// is a keyword, as the key it names.
enum DotenvLine {
    static func paint(_ line: ArraySlice<UInt16>, _ canvas: inout RoleCanvas) {
        var end = line.endIndex
        if end > line.startIndex, line[end - 1] == carriageReturn { end -= 1 }
        var start = skipBlanks(line, from: line.startIndex, to: end)
        guard start < end else { return }
        if line[start] == hash {
            canvas.paint(start..<end, .comment)
            return
        }
        let exported = startsWithExport(line, at: start, end: end)
        if exported {
            canvas.paint(start..<start + export.count, .keyword)
            start = skipBlanks(line, from: start + export.count, to: end)
        }
        guard let equals = line[start..<end].firstIndex(of: equalsSign) else {
            // `export KEY` marks a key without giving it a value.
            if exported { canvas.paint(start..<trimBlanks(line, from: start, to: end), .keyword) }
            return
        }
        canvas.paint(start..<trimBlanks(line, from: start, to: equals), .keyword)
        let valueStart = skipBlanks(line, from: equals + 1, to: end)
        let valueEnd = trimBlanks(line, from: valueStart, to: end)
        guard valueStart < valueEnd else { return }
        canvas.paint(valueStart..<valueEnd, .string)
        if line[valueStart] != singleQuote { paintReferences(line, in: valueStart..<valueEnd, &canvas) }
    }

    /// Paints `$VAR` and `${VAR}` in a value; a `\` keeps the unit after it as text.
    private static func paintReferences(_ line: ArraySlice<UInt16>, in value: Range<Int>, _ canvas: inout RoleCanvas) {
        var index = value.lowerBound
        while index < value.upperBound {
            if line[index] == backslash {
                index += 2
                continue
            }
            guard line[index] == dollar, index + 1 < value.upperBound else {
                index += 1
                continue
            }
            let next = line[index + 1]
            if next == openBrace, let close = line[(index + 2)..<value.upperBound].firstIndex(of: closeBrace) {
                canvas.paint(index..<close + 1, .keyword)
                index = close + 1
            } else if isNameStart(next) {
                var nameEnd = index + 2
                while nameEnd < value.upperBound, isNameStart(line[nameEnd]) || isDigit(line[nameEnd]) { nameEnd += 1 }
                canvas.paint(index..<nameEnd, .keyword)
                index = nameEnd
            } else {
                index += 1
            }
        }
    }

    private static func startsWithExport(_ line: ArraySlice<UInt16>, at start: Int, end: Int) -> Bool {
        let after = start + export.count
        return after < end && line[start..<after].elementsEqual(export) && isBlank(line[after])
    }

    private static func skipBlanks(_ line: ArraySlice<UInt16>, from start: Int, to end: Int) -> Int {
        var index = start
        while index < end, isBlank(line[index]) { index += 1 }
        return index
    }

    private static func trimBlanks(_ line: ArraySlice<UInt16>, from start: Int, to end: Int) -> Int {
        var index = end
        while index > start, isBlank(line[index - 1]) { index -= 1 }
        return index
    }

    // A byte order mark counts as a blank: it starts the first line of some files.
    private static func isBlank(_ unit: UInt16) -> Bool { unit == 0x20 || unit == 0x09 || unit == 0xFEFF }
    private static func isNameStart(_ unit: UInt16) -> Bool {
        (0x41...0x5A).contains(unit) || (0x61...0x7A).contains(unit) || unit == 0x5F
    }
    private static func isDigit(_ unit: UInt16) -> Bool { (0x30...0x39).contains(unit) }

    private static let export = Array("export".utf16)
    private static let carriageReturn: UInt16 = 0x0D
    private static let hash: UInt16 = 0x23
    private static let equalsSign: UInt16 = 0x3D
    private static let singleQuote: UInt16 = 0x27
    private static let backslash: UInt16 = 0x5C
    private static let dollar: UInt16 = 0x24
    private static let openBrace: UInt16 = 0x7B
    private static let closeBrace: UInt16 = 0x7D
}
