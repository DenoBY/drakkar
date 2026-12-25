/// Why a flow change could not be made.
package enum FlowStoreError: Error, Sendable, Hashable {
    case noSuchFlow(String)
    /// No line, or for a group change no group, with that id.
    case noSuchLine(flow: String, line: String)
    /// A line's name or a group's id that is not a valid ``FlowSlug``.
    case invalidLineID(String)
    /// A flow name that is empty after trimming.
    case emptyName
    /// The flow's `flow.json` cannot be read, or has an entry that cannot; the flow is not changed
    /// until it is fixed, so a hand edit in it is never overwritten.
    case brokenManifest(flow: String)
    case writeFailed(path: String, reason: String)
    /// The line, or the flow when `line` is `nil`, is no longer what the user was shown: an Allow
    /// or an Undo would act on something else.
    case changedSince(flow: String, line: String?)
    /// A path a file of a line's folder cannot have: absolute, climbing out with `..`, hidden, the file with the line's
    /// text in any case, or through a symlink.
    case invalidFilePath(String)
    /// A path already taken in the line's folder, in any case.
    case fileTaken(String)
    /// No file `path` in the folder of `line`.
    case noSuchFile(flow: String, line: String, path: String)
    /// A folder Import was given that is no flow, or holds what a flow must not bring along.
    case notImportable(reason: String)
}

extension FlowStoreError: UserFacingError {
    package var sentence: String {
        switch self {
        case .noSuchFlow, .emptyName, .changedSince, .fileTaken:
            phrase.prefix(1).uppercased() + phrase.dropFirst() + "."
        // A name of the user's opens these: it stays as written.
        case .noSuchLine, .invalidLineID, .brokenManifest, .invalidFilePath, .noSuchFile, .notImportable: phrase + "."
        case .writeFailed(_, let reason): reason.hasSuffix(".") ? reason : reason + "."
        }
    }

    /// The reason as it follows the failed action, `Couldn’t save: `; the agent reads ``toolAnswer`` instead.
    package var phrase: String {
        switch self {
        case .noSuchFlow(let flow): "the flow \(flow) is gone"
        case .noSuchLine(_, let line): "\(line) is no longer in the flow"
        case .invalidLineID(let line): "“\(line)” cannot be a file name"
        case .emptyName: "the name is empty"
        case .brokenManifest(let flow): "\(flow)/\(FlowFile.manifestName) cannot be read; fix it first"
        case .writeFailed(_, let reason): reason
        case .changedSince: "it changed since it was shown; look at it again"
        case .invalidFilePath(let path): "“\(path)” cannot be a file of this folder"
        case .fileTaken(let path): "the folder already has \(path)"
        case .noSuchFile(_, _, let path): "\(path) is no longer in the folder"
        case .notImportable(let reason): reason
        }
    }
}
