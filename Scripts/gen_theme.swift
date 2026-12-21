// Generates Sources/DrakkarCore/Design/DesignTokens+Generated.swift and Design/tokens.css (custom
// properties for the component kit and mockups) from Design/tokens.json (the design system export).
// A value the generator cannot carry into Swift fails the run instead of being left out.
// Run: swift Scripts/gen_theme.swift

import Foundation

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let input = root.appendingPathComponent("Design/tokens.json")
let output = root.appendingPathComponent("Sources/DrakkarCore/Design/DesignTokens+Generated.swift")
let cssOutput = root.appendingPathComponent("Design/tokens.css")

struct Token: Decodable {
    let name: String
    var value: String
    let usage: String?
    /// A colour token that is another colour token at an alpha: `"of": "status-working", "alpha": 0.22`.
    let of: String?
    let alpha: Double?
}

struct TextStyle: Decodable {
    let name: String
    let fontSize: String
    let lineHeight: String
    let fontWeight: Int
    let letterSpacing: String?
    let usage: String?
}

struct TextGroup: Decodable {
    let family: String
    let styles: [TextStyle]
}

struct Tokens: Decodable {
    struct Colors: Decodable { let tokens: [Token] }
    struct Families: Decodable {
        let sans: String
        let mono: String
    }
    struct Types: Decodable {
        let families: Families
        let groups: [TextGroup]
    }
    struct List: Decodable { let tokens: [Token] }

    let color: Colors
    let type: Types
    let spacing: List
    let radius: List
    let size: List
    let opacity: List?
    let terminal: List
    let shadow: List
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

/// The top-level keys this generator reads or knowingly skips; any other is a family it would drop.
let knownKeys: Set = [
    "name", "version", "meta", "color", "type", "spacing", "radius", "size", "opacity", "terminal", "shadow",
]

/// `surface-terminal` → `surfaceTerminal`; a leading digit gets `prefix`.
func identifier(_ name: String, dropping prefix: String = "", digitPrefix: String = "") -> String {
    var raw = name
    if !prefix.isEmpty, raw.hasPrefix(prefix + "-") { raw.removeFirst(prefix.count + 1) }
    let parts = raw.split(separator: "-").map(String.init)
    var id = parts[0] + parts.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
    if let first = id.first, first.isNumber { id = digitPrefix + id }
    return id
}

/// A length in points: `12px`, or a bare number as in the design system's grammar.
func px(_ value: String) -> String? {
    let number = value.hasSuffix("px") ? String(value.dropLast(2)) : value
    return Double(number) == nil ? nil : number
}

func points(_ value: String, of name: String) -> String {
    guard let number = px(value) else { fail("Unknown unit in \(value) for \(name): only px lengths reach Swift") }
    return number
}

func doc(_ usage: String?, indent: String) -> String {
    guard let usage, !usage.isEmpty else { return "" }
    return "\(indent)/// \(usage)\n"
}

let data: Data
let tokens: Tokens
do {
    data = try Data(contentsOf: input)
    tokens = try JSONDecoder().decode(Tokens.self, from: data)
} catch {
    fail("Cannot read \(input.path): \(error)")
}
if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
    let unknown = Set(object.keys).subtracting(knownKeys)
    if !unknown.isEmpty {
        fail("Unknown token families \(unknown.sorted()): teach Scripts/gen_theme.swift to emit them")
    }
}

var colorValues = Dictionary(tokens.color.tokens.map { ($0.name, $0.value) }, uniquingKeysWith: { first, _ in first })

/// The token name inside `{name}`, or nil for a plain value.
func reference(_ value: String) -> String? {
    guard value.hasPrefix("{"), value.hasSuffix("}") else { return nil }
    return String(value.dropFirst().dropLast())
}

func resolve(_ value: String) -> String {
    guard let name = reference(value) else { return value }
    guard let target = colorValues[name] else { fail("Unknown token reference \(value)") }
    return resolve(target)
}

/// `#77A6CB` → (119, 166, 203).
func channels(_ hex: String, of name: String) -> (Int, Int, Int) {
    guard hex.hasPrefix("#"), hex.count == 7, let value = Int(hex.dropFirst(), radix: 16) else {
        fail("\(name) takes an alpha of a #rrggbb colour, not \(hex)")
    }
    return (value >> 16, (value >> 8) & 0xFF, value & 0xFF)
}

/// `0.22` → `.22`, as the design system's rgba values write it.
func alphaText(_ alpha: Double) -> String {
    let text = String(format: "%g", alpha)
    return text.hasPrefix("0.") ? String(text.dropFirst()) : text
}

/// The rgba value of each `of` + `alpha` token, which the design system reads in place of the reference.
var derivedValues: [String: String] = [:]
for token in tokens.color.tokens {
    switch (token.of, token.alpha) {
    case (nil, nil): continue
    case (let base?, let alpha?):
        guard let target = colorValues[base] else { fail("Unknown colour \(base) under \(token.name)") }
        let (red, green, blue) = channels(resolve(target), of: token.name)
        derivedValues[token.name] = "rgba(\(red),\(green),\(blue),\(alphaText(alpha)))"
    default: fail("\(token.name) needs both of and alpha")
    }
}

/// Whether two rgba values are one colour, however their alpha is written (`.30` and `.3`).
func sameRGBA(_ first: String, _ second: String) -> Bool {
    func numbers(_ value: String) -> [Double] {
        value.drop { $0 != "(" }.dropFirst().dropLast().split(separator: ",").compactMap {
            Double($0.trimmingCharacters(in: .whitespaces))
        }
    }
    return numbers(first) == numbers(second)
}

/// Keeps the design system's copy of each derived value in Design/tokens.json in step with its base colour.
let staleValues = tokens.color.tokens.filter { token in
    derivedValues[token.name].map { !sameRGBA($0, token.value) } ?? false
}
if !staleValues.isEmpty {
    var text = String(decoding: data, as: UTF8.self)
    for token in staleValues {
        let old = "\"name\": \"\(token.name)\", \"value\": \"\(token.value)\""
        guard let range = text.range(of: old), let value = derivedValues[token.name] else {
            fail("Cannot find the value of \(token.name) in \(input.path) to update it")
        }
        text.replaceSubrange(range, with: "\"name\": \"\(token.name)\", \"value\": \"\(value)\"")
        print("Updated \(token.name) in Design/tokens.json to \(value)")
    }
    do {
        try text.write(to: input, atomically: true, encoding: .utf8)
    } catch {
        fail("Cannot write \(input.path): \(error)")
    }
}
for (name, value) in derivedValues { colorValues[name] = value }

func rgba(_ raw: String) -> String {
    let value = resolve(raw)
    if value.hasPrefix("#"), value.count == 7, let hex = UInt32(value.dropFirst(), radix: 16) {
        return "RGBA(hex: 0x\(String(format: "%06X", hex)))"
    }
    if value.hasPrefix("#"), value.count == 9, let hex = UInt32(value.dropFirst(), radix: 16) {
        let alpha = String(format: "%.2f", Double(hex & 0xFF) / 255)
        return "RGBA(hex: 0x\(String(format: "%06X", hex >> 8)), alpha: \(alpha))"
    }
    if value.hasPrefix("rgba(") {
        let parts = value.dropFirst(5).dropLast().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 4, let r = Int(parts[0]), let g = Int(parts[1]), let b = Int(parts[2]),
            Double(parts[3]) != nil
        else {
            fail("Bad colour \(value)")
        }
        let hex = String(format: "%02X%02X%02X", r, g, b)
        let alpha = parts[3].hasPrefix(".") ? "0" + parts[3] : parts[3]
        return "RGBA(hex: 0x\(hex), alpha: \(alpha))"
    }
    fail("Bad colour \(value)")
}

/// A colour inside a composite value: a reference to a colour token stays a reference in Swift.
func swiftColor(_ value: String) -> String {
    if let name = reference(value) {
        guard colorValues[name] != nil, !name.hasPrefix("mac-") else { fail("Unknown colour reference \(value)") }
        return "Color.\(identifier(name))"
    }
    return rgba(value)
}

/// A CSS `box-shadow` (`[inset] x y [blur [spread]] colour`) in the DTCG shadow shape.
struct Shadow {
    var offsetX = "0"
    var offsetY = "0"
    var blur = "0"
    var spread = "0"
    var color = ""
    var inset = false

    init(_ value: String, name: String) {
        var lengths: [String] = []
        var colorPart: String?
        var rest = Substring(value.trimmingCharacters(in: .whitespaces))
        while !rest.isEmpty {
            let part: Substring
            if rest.hasPrefix("rgba(") || rest.hasPrefix("rgb("), let close = rest.firstIndex(of: ")") {
                part = rest[...close]
            } else {
                part = rest.prefix { $0 != " " }
            }
            rest = rest.dropFirst(part.count).drop { $0 == " " }
            let word = String(part)
            if word == "inset" {
                inset = true
            } else if word.hasPrefix("#") || word.hasPrefix("rgb") || word.hasPrefix("{") {
                guard colorPart == nil else { fail("Two colours in shadow \(name): \(value)") }
                colorPart = word
            } else if let length = px(word) {
                lengths.append(length)
            } else {
                fail("Unknown part \(word) in shadow \(name): \(value)")
            }
        }
        guard (2...4).contains(lengths.count), let colorPart else { fail("Bad shadow \(name): \(value)") }
        offsetX = lengths[0]
        offsetY = lengths[1]
        if lengths.count > 2 { blur = lengths[2] }
        if lengths.count > 3 { spread = lengths[3] }
        color = swiftColor(colorPart)
    }
}

var out = """
    // swift-format-ignore-file
    // Generated by Scripts/gen_theme.swift from Design/tokens.json. Do not edit.

    // swiftlint:disable all

    extension DesignTokens {

    """

out += "    package enum Color {\n"
for token in tokens.color.tokens where !token.name.hasPrefix("mac-") {
    out += doc(token.usage, indent: "        ")
    out += "        package static let \(identifier(token.name)) = \(rgba(colorValues[token.name] ?? token.value))\n"
}
out += "    }\n\n"

out += "    package enum Font {\n"
out +=
    "        package static let sans = \"\(tokens.type.families.sans.split(separator: ",")[0].replacingOccurrences(of: "\"", with: ""))\"\n"
out +=
    "        package static let mono = \"\(tokens.type.families.mono.split(separator: ",")[0].replacingOccurrences(of: "\"", with: ""))\"\n"
out += "    }\n\n"

// Chrome sizes follow Interface font size (`InterfaceScale`); these keep their own: code, the editor and the
// transcript are mono text sized by their own settings, scroller and radius values are drawn shapes.
let unscaledText: Set = ["terminal", "code", "editor", "editor-strong"]
let unscaledSizePrefix = "size-scroller"

/// Letter spacing in em, as `TextStyle.tracking` keeps it.
func tracking(_ value: String?, size: String, of name: String) -> String {
    guard let value else { return "0" }
    if value.hasSuffix("em"), let em = Double(value.dropLast(2)) { return String(format: "%g", em) }
    if let points = px(value).flatMap(Double.init), let fontSize = Double(size) {
        return String(format: "%g", points / fontSize)
    }
    fail("Unknown unit in letter spacing \(value) of \(name): use em or px")
}

var cssText: [(family: String, style: TextStyle)] = []
var textBase = ""
var textScaled = ""
for group in tokens.type.groups {
    guard ["sans", "mono"].contains(group.family) else { fail("Unknown font family \(group.family)") }
    for style in group.styles {
        guard style.fontSize.hasSuffix("px"), let size = px(style.fontSize) else {
            fail("Bad font size \(style.fontSize) of \(style.name)")
        }
        guard [400, 500, 600, 700].contains(style.fontWeight) else {
            fail("Font weight \(style.fontWeight) of \(style.name) has no face in TextStyle.nsFont: add it there first")
        }
        cssText.append((group.family, style))
        let line: String
        if style.lineHeight.hasSuffix("px"), let value = px(style.lineHeight) {
            line = value
        } else if let factor = Double(style.lineHeight), let points = Double(size) {
            line = String(format: "%g", (factor * points * 100).rounded() / 100)
        } else {
            fail("Bad line height \(style.lineHeight) of \(style.name)")
        }
        let tracking = tracking(style.letterSpacing, size: size, of: style.name)
        let family = group.family == "mono" ? "Font.mono" : "Font.sans"
        let name = identifier(style.name)
        textBase += "            package static let \(name) = TextStyle(family: \(family), size: \(size), "
        textBase += "lineHeight: \(line), weight: \(style.fontWeight), tracking: \(tracking))\n"
        textScaled += doc(style.usage, indent: "        ")
        if unscaledText.contains(style.name) {
            textScaled += "        package static let \(name) = Base.\(name)\n"
        } else {
            textScaled += "        package static var \(name): TextStyle "
            textScaled += "{ Base.\(name).scaled(by: InterfaceScale.factor) }\n"
        }
    }
}
out += "    package enum Text {\n"
out += textScaled
out += "\n        /// The styles at Interface font size 13, before `InterfaceScale`.\n"
out += "        package enum Base {\n" + textBase + "        }\n"
out += "    }\n\n"

for (name, list, prefix, scaled) in [
    ("Space", tokens.spacing, "space", { (_: String) in true }),
    ("Radius", tokens.radius, "radius", { (_: String) in false }),
    ("Size", tokens.size, "size", { (token: String) in !token.hasPrefix(unscaledSizePrefix) }),
] {
    var base = ""
    var values = ""
    for token in list.tokens {
        let id = identifier(token.name, dropping: prefix, digitPrefix: "s")
        values += doc(token.usage, indent: "        ")
        if prefix == "radius", token.value.hasSuffix("%"), let percent = Double(token.value.dropLast()) {
            let share = String(format: "%g", percent / 100)
            values += "        package static func \(id)(side: Double) -> Double { side * \(share) }\n"
            continue
        }
        let value = points(token.value, of: token.name)
        if scaled(token.name) {
            base += "            package static let \(id): Double = \(value)\n"
            values += "        package static var \(id): Double { InterfaceScale.length(Base.\(id)) }\n"
        } else {
            values += "        package static let \(id): Double = \(value)\n"
        }
    }
    out += "    package enum \(name) {\n" + values
    if !base.isEmpty {
        out += "\n        /// The scaled values at Interface font size 13, before `InterfaceScale`.\n"
        out += "        package enum Base {\n" + base + "        }\n"
    }
    out += "    }\n\n"
}

out += "    package enum Shadow {\n"
for token in tokens.shadow.tokens {
    let shadow = Shadow(token.value, name: token.name)
    out += doc(token.usage, indent: "        ")
    out += "        package static let \(identifier(token.name, dropping: "shadow")) = ShadowStyle(\n"
    out += "            offsetX: \(shadow.offsetX), offsetY: \(shadow.offsetY), blur: \(shadow.blur), "
    out += "spread: \(shadow.spread), color: \(shadow.color), inset: \(shadow.inset)\n"
    out += "        )\n"
}
out += "    }\n\n"

for (name, list, prefix) in [("Opacity", tokens.opacity, "opacity"), ("Terminal", tokens.terminal, "terminal")] {
    guard let list else { continue }
    out += "    package enum \(name) {\n"
    for token in list.tokens {
        guard Double(token.value) != nil else { fail("Bad number \(token.value) for \(token.name)") }
        out += doc(token.usage, indent: "        ")
        out += "        package static let \(identifier(token.name, dropping: prefix)): Double = \(token.value)\n"
    }
    out += "    }\n\n"
}
out.removeLast()
out += "}\n"

do {
    try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
    try out.write(to: output, atomically: true, encoding: .utf8)
} catch {
    fail("Cannot write \(output.path): \(error)")
}
print("Wrote \(output.path)")

// MARK: - CSS

/// `{surface-pressed}` → `var(--surface-pressed)`, also inside a composite value such as a shadow.
func cssValue(_ value: String) -> String {
    var css = ""
    var rest = Substring(value)
    while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
        css += rest[..<open] + "var(--\(rest[rest.index(after: open)..<close]))"
        rest = rest[rest.index(after: close)...]
    }
    return css + rest
}

var css = """
    /* Generated by Scripts/gen_theme.swift from Design/tokens.json. Do not edit. */
    /* Sizes are at Interface font size 13, as in the design system. */

    :root {

    """
for token in tokens.color.tokens {
    css += "  --\(token.name): \(cssValue(colorValues[token.name] ?? token.value));\n"
}
css += "\n"
for list in [tokens.spacing, tokens.radius, tokens.size, tokens.shadow] + [tokens.opacity].compactMap({ $0 }) {
    for token in list.tokens { css += "  --\(token.name): \(cssValue(token.value));\n" }
    css += "\n"
}
css += "  --font-sans: \(tokens.type.families.sans);\n"
css += "  --font-mono: \(tokens.type.families.mono);\n"
for (_, style) in cssText {
    css += "  --text-\(style.name)-size: \(style.fontSize);\n"
    css += "  --text-\(style.name)-line: \(style.lineHeight);\n"
    css += "  --text-\(style.name)-weight: \(style.fontWeight);\n"
}
css += "}\n\n/* Text styles as classes: font, size, line height, weight, tracking. */\n"
for (family, style) in cssText {
    css += ".t-\(style.name) { font: \(style.fontWeight) \(style.fontSize)/\(style.lineHeight) var(--font-\(family))"
    if let tracking = style.letterSpacing { css += "; letter-spacing: \(tracking)" }
    css += "; }\n"
}

do {
    try css.write(to: cssOutput, atomically: true, encoding: .utf8)
} catch {
    fail("Cannot write \(cssOutput.path): \(error)")
}
print("Wrote \(cssOutput.path)")
