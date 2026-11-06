/// Strips over folded unchanged lines, in Review's diff and in Merge….
package nonisolated enum UnchangedFold {
    /// Lines one step on a strip opens; a strip that hides no more than this opens whole.
    package static let step = 40
}
