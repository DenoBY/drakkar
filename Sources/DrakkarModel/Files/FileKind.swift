/// What is at a path on a machine's disk.
package enum FileKind: String, Codable, Sendable, Hashable {
    case file
    case folder
}
