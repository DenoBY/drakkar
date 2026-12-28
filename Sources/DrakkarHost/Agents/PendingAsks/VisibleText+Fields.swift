import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension VisibleText {
    /// Every field with its value, for what an agent asks in no shape of its own; the value alone of a single text.
    static func of(_ fields: [String: JSONValue]) -> String {
        if fields.count == 1, let only = fields.values.first?.stringValue { return of(only) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let lines = fields.sorted { $0.key < $1.key }.map { key, value in
            "\(key): \(value.stringValue ?? (try? encoder.encode(value))?.lossyUTF8 ?? "")"
        }
        return of(lines.joined(separator: "\n"))
    }
}
