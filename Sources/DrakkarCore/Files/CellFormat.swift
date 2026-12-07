import Foundation

/// The number format of a spreadsheet cell, compiled from its format code: how a number in the cell reads.
///
/// Shown the same on every Mac: a point before decimals, a comma between thousands, dates and times in ISO 8601.
/// Fixed decimals, thousands, percents, literal text and currency symbols, and sections for negatives and zero are
/// kept; fractions, scientific notation and conditions read as General, and colors are dropped.
enum CellFormat: Sendable, Hashable {
    /// The shortest form that fits about eleven characters, as Excel's General.
    case general
    /// A format of digits, with up to four sections: positive, negative, zero and text.
    case number([NumberSection])
    /// A date, a time or both.
    case date(DateLayout)

    /// True for a format that shows a number as a date or a time.
    var isDate: Bool {
        if case .date = self { return true }
        return false
    }

    /// Compiles a format code; a code with parts this reader does not show reads as General.
    init(code: String) {
        guard code.contains(where: { !$0.isWhitespace }) else {
            self = .general
            return
        }
        let sections = Self.sections(of: code)
        if let layout = DateLayout(section: sections.first ?? "") {
            self = .date(layout)
            return
        }
        var compiled: [NumberSection] = []
        for section in sections.prefix(3) {
            guard let number = NumberSection(section) else {
                self = .general
                return
            }
            compiled.append(number)
        }
        let plain =
            compiled.count == 1 && compiled[0].isGeneral && compiled[0].prefix.isEmpty && compiled[0].suffix.isEmpty
        self = plain ? .general : .number(compiled)
    }

    /// Compiles a built-in format by its number, `0` to `49`, or the format a workbook declares under that number.
    init(id: Int, declared: [Int: String]) {
        if let code = declared[id] {
            self.init(code: code)
        } else if let code = Self.builtIn[id] {
            self.init(code: code)
        } else if (27...36).contains(id) || (50...58).contains(id) {
            // East Asian dates, whose codes depend on the language of Excel.
            self.init(code: "yyyy-mm-dd")
        } else {
            self = .general
        }
    }

    /// Formats a number.
    ///
    /// - Parameters:
    ///   - value: The number in the cell.
    ///   - date1904: True when the workbook counts dates from 1904.
    /// - Returns: The text, and whether it reads as a date or a time; a date out of Excel's range reads as General.
    func format(_ value: Double, date1904: Bool) -> (text: String, isDate: Bool) {
        switch self {
        case .general:
            return (Self.general(value), false)
        case .date(let layout):
            guard let text = layout.format(value, date1904: date1904) else { return (Self.general(value), false) }
            return (text, true)
        case .number(let sections):
            return (Self.format(value, sections: sections), false)
        }
    }

    private static func format(_ value: Double, sections: [NumberSection]) -> String {
        switch (value, sections.count) {
        case (..<0, 2...):
            return sections[1].format(-value).text
        case (0, 3...):
            return sections[2].format(0).text
        default:
            let (text, isZero) = sections[0].format(abs(value))
            return value < 0 && !isZero ? "-" + text : text
        }
    }

    // MARK: - General

    /// Formats a number as Excel's General does in a column of the usual width: up to eleven characters, in
    /// scientific notation past them.
    static func general(_ value: Double) -> String {
        guard value.isFinite else { return "#NUM!" }
        let magnitude = abs(value)
        guard magnitude != 0 else { return "0" }
        let sign = value < 0 ? "-" : ""
        if magnitude >= 1e11 || magnitude < 1e-5 { return sign + scientific(magnitude) }
        if magnitude == magnitude.rounded(.down) { return sign + String(Int64(magnitude)) }
        let integerDigits = magnitude < 1 ? 1 : Int(log10(magnitude).rounded(.down)) + 1
        return sign + trimmed(decimal(magnitude, places: max(0, 10 - integerDigits)))
    }

    private static func scientific(_ magnitude: Double) -> String {
        var exponent = Int(log10(magnitude).rounded(.down))
        var mantissa = decimal(magnitude / pow(10, Double(exponent)), places: 5)
        if mantissa.hasPrefix("10") {
            exponent += 1
            mantissa = decimal(magnitude / pow(10, Double(exponent)), places: 5)
        }
        return trimmed(mantissa) + "E" + (exponent < 0 ? "-" : "+") + zeroPadded(abs(exponent), 2)
    }

    /// Drops the zeros at the end of the decimals, and the point when none are left.
    private static func trimmed(_ text: String) -> String {
        guard text.contains(".") else { return text }
        var text = Substring(text)
        while text.last == "0" { text = text.dropLast() }
        if text.last == "." { text = text.dropLast() }
        return String(text)
    }

    /// Rounds a number that is not negative to `places` decimals and writes them all: `2.50`.
    ///
    /// Excel keeps 15 significant digits and rounds half away from zero in them: 2.675 to two places is 2.68,
    /// where the binary number under it would round down.
    static func decimal(_ magnitude: Double, places: Int) -> String {
        // Past the exponents `Decimal` holds, a number is rounded as binary: no 15th digit is left to matter.
        let magnitude = magnitude < 1e-30 ? 0 : magnitude
        guard magnitude < 1e30 else { return String(format: "%.\(places)f", magnitude) }
        var exact = Decimal(string: String(format: "%.15g", magnitude)) ?? Decimal(magnitude)
        var rounded = Decimal()
        NSDecimalRound(&rounded, &exact, places, .plain)
        let text = rounded.description
        guard places > 0 else { return text }
        let parts = text.split(separator: ".", maxSplits: 1)
        let decimals = parts.count == 2 ? parts[1] : ""
        return parts[0] + "." + decimals + String(repeating: "0", count: max(0, places - decimals.count))
    }

    // MARK: - Format codes

    /// Splits a format code at `;` outside quotes, brackets and escapes.
    static func sections(of code: String) -> [String] {
        var sections: [String] = []
        var current = ""
        var tokens = FormatTokens(code)
        while let token = tokens.next() {
            if case .literal(";", raw: true) = token {
                sections.append(current)
                current = ""
            } else {
                current += token.source
            }
        }
        sections.append(current)
        return sections
    }

    /// The format codes Excel knows by number and does not write into a workbook.
    private static let builtIn: [Int: String] = [
        0: "General", 1: "0", 2: "0.00", 3: "#,##0", 4: "#,##0.00",
        5: "\"$\"#,##0_);(\"$\"#,##0)", 6: "\"$\"#,##0_);[Red](\"$\"#,##0)",
        7: "\"$\"#,##0.00_);(\"$\"#,##0.00)", 8: "\"$\"#,##0.00_);[Red](\"$\"#,##0.00)",
        9: "0%", 10: "0.00%", 11: "0.00E+00", 12: "# ?/?", 13: "# ??/??",
        14: "m/d/yyyy", 15: "d-mmm-yy", 16: "d-mmm", 17: "mmm-yy", 18: "h:mm AM/PM", 19: "h:mm:ss AM/PM",
        20: "h:mm", 21: "h:mm:ss", 22: "m/d/yyyy h:mm",
        37: "#,##0_);(#,##0)", 38: "#,##0_);[Red](#,##0)", 39: "#,##0.00_);(#,##0.00)",
        40: "#,##0.00_);[Red](#,##0.00)",
        41: "_(* #,##0_);_(* \\(#,##0\\);_(* \"-\"_);_(@_)",
        42: "_(\"$\"* #,##0_);_(\"$\"* \\(#,##0\\);_(\"$\"* \"-\"_);_(@_)",
        43: "_(* #,##0.00_);_(* \\(#,##0.00\\);_(* \"-\"??_);_(@_)",
        44: "_(\"$\"* #,##0.00_);_(\"$\"* \\(#,##0.00\\);_(\"$\"* \"-\"??_);_(@_)",
        45: "mm:ss", 46: "[h]:mm:ss", 47: "mmss.0", 48: "##0.0E+0", 49: "@",
    ]
}

/// One section of a format of digits: literal text around one number.
struct NumberSection: Sendable, Hashable {
    var prefix = ""
    var suffix = ""
    /// The integer digits always shown: the `0`s before the point.
    var integerZeros = 0
    var minimumDecimals = 0
    var maximumDecimals = 0
    var hasPoint = false
    var hasDigits = false
    var groupsThousands = false
    /// The `%` signs: each multiplies by 100.
    var percents = 0
    /// The commas after the last integer digit: each divides by 1000.
    var thousandsScale = 0
    /// True for a section whose number is `General`, with literal text around it.
    var isGeneral = false

    /// Compiles a section; `nil` for fractions, scientific notation, conditions and text between digits.
    init?(_ code: String) {
        var compiler = SectionCompiler()
        var tokens = FormatTokens(code)
        while let token = tokens.next() {
            guard compiler.take(token, nextIsDigit: tokens.nextIsDigit) else { return nil }
        }
        self = compiler.finished()
    }

    fileprivate init() {}

    /// Formats a number that is not negative.
    ///
    /// - Returns: The text, and whether the digits it shows are all zero.
    func format(_ magnitude: Double) -> (text: String, isZero: Bool) {
        if isGeneral {
            let text = CellFormat.general(magnitude)
            return (prefix + text + suffix, text == "0")
        }
        guard hasDigits else { return (prefix + suffix, true) }
        let scaled = magnitude * pow(100, Double(percents)) / pow(1000, Double(thousandsScale))
        let digits = CellFormat.decimal(scaled, places: maximumDecimals)
        let parts = digits.split(separator: ".", maxSplits: 1)
        var decimals = parts.count == 2 ? parts[1] : ""
        while decimals.count > minimumDecimals, decimals.last == "0" { decimals = decimals.dropLast() }
        var integer = parts[0] == "0" && integerZeros == 0 ? "" : String(parts[0])
        if integer.count < integerZeros {
            integer = String(repeating: "0", count: integerZeros - integer.count) + integer
        }
        if groupsThousands { integer = Self.grouped(integer) }
        let number = hasPoint ? integer + "." + decimals : integer
        let isZero = !digits.contains { $0 != "0" && $0 != "." }
        return (prefix + number + suffix, isZero)
    }

    private static func grouped(_ integer: String) -> String {
        var text = ""
        for (position, digit) in integer.enumerated() {
            if position > 0, (integer.count - position) % 3 == 0 { text.append(",") }
            text.append(digit)
        }
        return text
    }
}

/// Reads the tokens of a section into a ``NumberSection``, one at a time.
private struct SectionCompiler {
    private var section = NumberSection()
    private var inDecimals = false
    /// Commas after an integer digit: thousands when another digit follows, a scale by 1000 each otherwise.
    private var pendingCommas = 0
    private var digitsEnded = false
    private var hasText = false

    /// Takes a token; `false` for one this reader does not show.
    mutating func take(_ token: FormatToken, nextIsDigit: Bool) -> Bool {
        switch token {
        case .digit(let digit):
            return takeDigit(digit)
        case .literal(".", raw: true) where !section.hasPoint && (section.hasDigits || nextIsDigit):
            return takePoint()
        case .literal(",", raw: true) where section.hasDigits && !digitsEnded:
            pendingCommas += 1
        case .general:
            guard !section.hasDigits else { return false }
            section.isGeneral = true
            section.hasDigits = true
        case .unsupported:
            return false
        case .literal(let text, _):
            return takeLiteral(text)
        case .text:
            hasText = true
        case .skipped, .dateLetter, .elapsed:
            break
        }
        return true
    }

    func finished() -> NumberSection {
        var section = section
        section.thousandsScale += pendingCommas
        // A number in a cell formatted as text, `@`, reads as General.
        if hasText && !section.hasDigits { section.isGeneral = true }
        return section
    }

    private mutating func takeDigit(_ digit: Character) -> Bool {
        guard !digitsEnded else { return false }
        section.hasDigits = true
        if inDecimals {
            section.maximumDecimals += 1
            if digit == "0" { section.minimumDecimals += 1 }
        } else {
            if pendingCommas > 0 { section.groupsThousands = true }
            if digit == "0" { section.integerZeros += 1 }
        }
        pendingCommas = 0
        return true
    }

    private mutating func takePoint() -> Bool {
        guard !digitsEnded else { return false }
        section.thousandsScale += pendingCommas
        pendingCommas = 0
        section.hasPoint = true
        section.hasDigits = true
        inDecimals = true
        return true
    }

    private mutating func takeLiteral(_ text: String) -> Bool {
        let isScientific = (text == "E" || text == "e") && section.hasDigits
        guard text != "/", !isScientific else { return false }
        if text == "%" { section.percents += 1 }
        if section.hasDigits {
            section.thousandsScale += pendingCommas
            pendingCommas = 0
            digitsEnded = true
            section.suffix += text
        } else {
            section.prefix += text
        }
        return true
    }
}

/// How a date format shows a serial number: a day, a time or both, always in ISO 8601.
struct DateLayout: Sendable, Hashable {
    var hasDate = false
    var hasTime = false
    var hasSeconds = false
    /// The unit of elapsed time, `h`, `m` or `s`, for `[h]:mm`: hours past a day are not wrapped.
    var elapsed: Character?

    /// The layout of a date written as text in a cell without a date format: the day, and the time when it has one.
    init(dateWithTime: Bool) {
        hasDate = true
        hasTime = dateWithTime
        hasSeconds = dateWithTime
    }

    /// Reads the date and time letters of a section; `nil` when it has none.
    init?(section: String) {
        let (letters, elapsed) = Self.letters(of: section)
        guard !letters.isEmpty else { return nil }
        self.elapsed = elapsed
        for (position, letter) in letters.enumerated() {
            switch letter {
            case "y", "d": hasDate = true
            case "h": hasTime = true
            case "s":
                hasTime = true
                hasSeconds = true
            default:
                if Self.isMinutes(at: position, letters) { hasTime = true } else { hasDate = true }
            }
        }
    }

    /// The date and time letters of a section in order, a run of one letter as one, and the unit of elapsed time.
    private static func letters(of section: String) -> (letters: [Character], elapsed: Character?) {
        var letters: [Character] = []
        var elapsed: Character?
        var tokens = FormatTokens(section)
        while let token = tokens.next() {
            switch token {
            case .dateLetter(let letter) where letters.last != letter:
                letters.append(letter)
            case .elapsed(let unit):
                elapsed = elapsed ?? unit
                letters.append(unit)
            default:
                continue
            }
        }
        return (letters, elapsed)
    }

    /// True for an `m` right after hours or right before seconds: minutes, not the month.
    private static func isMinutes(at position: Int, _ letters: [Character]) -> Bool {
        position > 0 && letters[position - 1] == "h" || position + 1 < letters.count && letters[position + 1] == "s"
    }

    /// Formats a serial number: `2026-01-15`, `2026-01-15 14:30`, `14:30:05`; `nil` out of Excel's range.
    func format(_ serial: Double, date1904: Bool) -> String? {
        guard let moment = ExcelDate.moment(serial, date1904: date1904) else { return nil }
        let seconds = hasSeconds ? ":" + zeroPadded(moment.second, 2) : ""
        if let elapsed {
            let total = moment.totalSeconds
            switch elapsed {
            case "h": return "\(total / 3600):\(zeroPadded(total / 60 % 60, 2))" + seconds
            case "m": return "\(total / 60)" + seconds
            default: return "\(total)"
            }
        }
        let time = zeroPadded(moment.hour, 2) + ":" + zeroPadded(moment.minute, 2) + seconds
        switch (hasDate, hasTime) {
        case (true, true): return moment.isoDate + " " + time
        case (true, false): return moment.isoDate
        default: return time
        }
    }
}

/// The tokens of a format code, outside of which `;`, digits and letters mean something.
private enum FormatToken: Equatable {
    /// Text shown as is; `raw` when it stood bare in the code, not in quotes or after `\`.
    case literal(String, raw: Bool)
    /// `0`, `#` or `?`.
    case digit(Character)
    /// A letter of a date or time, in lower case: `y`, `m`, `d`, `h`, `s`.
    case dateLetter(Character)
    /// `[h]`, `[mm]`, `[ss]`: elapsed time.
    case elapsed(Character)
    case general
    /// `@`, the text of a text cell.
    case text
    /// A color, a locale, padding or fill: nothing to show.
    case skipped
    /// A condition such as `[>100]`.
    case unsupported

    /// The code the token came from, enough to split sections again.
    var source: String {
        switch self {
        case .literal(let text, let raw): raw ? text : text.map { "\\" + String($0) }.joined()
        case .digit(let digit): String(digit)
        case .dateLetter(let letter): String(letter)
        case .elapsed(let unit): "[\(unit)]"
        case .general: "General"
        case .text: "@"
        case .skipped: ""
        case .unsupported: "[>0]"
        }
    }
}

private struct FormatTokens {
    private let characters: [Character]
    private var position = 0

    init(_ code: String) {
        characters = Array(code)
    }

    /// True when the next token is a digit placeholder.
    var nextIsDigit: Bool {
        position < characters.count && "0#?".contains(characters[position])
    }

    mutating func next() -> FormatToken? {
        guard position < characters.count else { return nil }
        let character = characters[position]
        position += 1
        switch character {
        case "\"":
            let text = take { $0 != "\"" }
            position += 1
            return .literal(text, raw: false)
        case "\\":
            guard position < characters.count else { return .skipped }
            position += 1
            return .literal(String(characters[position - 1]), raw: false)
        case "_", "*":
            position += 1
            return .skipped
        case "[":
            let content = take { $0 != "]" }
            position += 1
            return bracket(content)
        case "0", "#", "?":
            return .digit(character)
        case "@":
            return .text
        default:
            return word(character)
        }
    }

    private mutating func word(_ character: Character) -> FormatToken {
        let rest = String(characters[(position - 1)...].prefix(7)).lowercased()
        if rest.hasPrefix("general") {
            position += 6
            return .general
        }
        if rest.hasPrefix("am/pm") {
            position += 4
            return .skipped
        }
        if rest.hasPrefix("a/p") {
            position += 2
            return .skipped
        }
        let lower = Character(character.lowercased())
        if "ymdhs".contains(lower) { return .dateLetter(lower) }
        // Excel reads `e` in a date as the year; in a number it starts scientific notation.
        return .literal(String(character), raw: true)
    }

    private func bracket(_ content: String) -> FormatToken {
        let lower = content.lowercased()
        if content.hasPrefix("$") {
            let symbol = content.dropFirst().prefix { $0 != "-" }
            return symbol.isEmpty ? .skipped : .literal(String(symbol), raw: false)
        }
        if let first = lower.first, "<>=".contains(first) { return .unsupported }
        if let unit = lower.first, "hms".contains(unit), lower.allSatisfy({ $0 == unit }) { return .elapsed(unit) }
        return .skipped
    }

    private mutating func take(while condition: (Character) -> Bool) -> String {
        let start = position
        while position < characters.count, condition(characters[position]) { position += 1 }
        return String(characters[start..<position])
    }
}
