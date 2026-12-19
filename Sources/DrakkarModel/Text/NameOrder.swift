/// How names sort where nothing else orders them.
///
/// The order people expect is their locale's, which needs ICU: Core gives it as `localized`.
package struct NameOrder: Sendable {
    private let test: @Sendable (String, String) -> Bool

    /// The order in which `precedes` holds true for a name before another.
    package init(_ precedes: @escaping @Sendable (String, String) -> Bool) {
        test = precedes
    }

    /// Case folded, then scalar by scalar (``Swift/StringProtocol/precedesIgnoringCase(_:)``).
    package static let caseless = NameOrder { $0.precedesIgnoringCase($1) }

    /// Whether `name` comes before `other`.
    package func precedes(_ name: String, _ other: String) -> Bool {
        test(name, other)
    }
}
