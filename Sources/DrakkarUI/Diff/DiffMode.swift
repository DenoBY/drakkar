/// How ``DiffView`` lays out a file diff; the switch over the diff changes it with `w`, `c` and `f`.
package nonisolated enum DiffMode: Sendable, Hashable, CaseIterable {
    /// Every line of the file with the changes inline.
    case wholeFile
    /// Only the hunks; unchanged code between them is folded.
    case changes
    /// The new file as it will be: no removed lines, markers in the margin.
    case final
}
