/// The most bytes of a file the editor reads: it opens nothing larger, and a conflict's side of more bytes
/// counts as a file kept whole.
package enum TextReadLimit {
    package static let bytes = 8 * 1024 * 1024
}
