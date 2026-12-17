/// A count with its noun: `1 line`, `3 lines`, `2 copies` with `many` given.
///
/// - Parameters:
///   - count: The number.
///   - one: The noun for one.
///   - many: The noun for any other count; `one` with an `s` when not given.
/// - Returns: The count and the noun.
package func plural(_ count: Int, _ one: String, _ many: String? = nil) -> String {
    "\(count) \(count == 1 ? one : many ?? one + "s")"
}
