/// How an editor reads the `.editorconfig` files above a file: the one read a host answers outside a project's
/// places.
package enum EditorConfigRead {
    /// The name of the file in every folder.
    package static let fileName = ".editorconfig"
    /// Files above this size are not read: a real one is a few lines, and a cloned repository is not to be trusted.
    package static let largestRead = 64 * 1024
}
