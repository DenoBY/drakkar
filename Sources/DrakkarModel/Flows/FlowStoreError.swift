/// Why a flow change could not be made.
package enum FlowStoreError: Error, Sendable, Hashable {
    case noSuchFlow(String)
    /// No line, or for a set change no set, with that id.
    case noSuchLine(flow: String, line: String)
    /// A line or set id that is not a valid ``FlowSlug``.
    case invalidLineID(String)
    /// A flow name that is empty after trimming.
    case emptyName
    /// The flow's `flow.json` cannot be read, or has a set that cannot; the flow is not changed
    /// until it is fixed, so a hand edit in it is never overwritten.
    case brokenManifest(flow: String)
    case writeFailed(path: String, reason: String)
    /// The line, or the flow when `line` is `nil`, is no longer what the user was shown: an Allow
    /// or an Undo would act on something else.
    case changedSince(flow: String, line: String?)
    /// A path a file of a skill folder cannot have: absolute, climbing out with `..`, hidden,
    /// `SKILL.md` in any case, or through a symlink.
    case invalidFilePath(String)
    /// A path already taken in the skill folder, in any case.
    case fileTaken(String)
    /// No file `path` next to the `SKILL.md` of skill `line`.
    case noSuchFile(flow: String, line: String, path: String)
}

extension FlowStoreError: UserFacingError {
    package var sentence: String {
        switch self {
        case .noSuchFlow, .emptyName, .changedSince, .fileTaken:
            phrase.prefix(1).uppercased() + phrase.dropFirst() + "."
        // A name of the user's opens these: it stays as written.
        case .noSuchLine, .invalidLineID, .brokenManifest, .invalidFilePath, .noSuchFile: phrase + "."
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
        case .invalidFilePath(let path): "“\(path)” cannot be a file of the skill"
        case .fileTaken(let path): "the skill already has \(path)"
        case .noSuchFile(_, _, let path): "\(path) is no longer in the skill"
        }
    }
}
