#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Why a flow file could not be read, worded for the person who edits it.
package struct FlowFileError: Error, Sendable, Hashable, UserFacingError, CustomStringConvertible {
    /// What is wrong with the file.
    package enum Problem: Sendable, Hashable {
        case unreadable(String)
        case notText
        /// `hook.json` that is not JSON with an object `hooks`.
        case invalidHook
        case invalidManifest(String)
        /// A group or an item of `flow.json` that is left out, such as a group without an id; the rest is read.
        case invalidEntry(String)
        /// A folder with more than `files` files or `megabytes` MB besides the one that holds the line's text.
        case folderTooBig(files: Int, megabytes: Int)
    }

    /// The file name, such as `hook.json`.
    package var file: String
    package var problem: Problem

    package init(file: String, problem: Problem) {
        self.file = file
        self.problem = problem
    }

    /// The problem in one phrase, such as `not UTF-8 text`.
    package var message: String {
        switch problem {
        case .unreadable(let reason): "cannot be read: \(reason)"
        case .notText: "not UTF-8 text"
        case .invalidHook: "not JSON with an object \"hooks\""
        case .invalidManifest(let reason), .invalidEntry(let reason): reason
        case .folderTooBig(let files, let megabytes):
            "the folder holds more than \(files) files or \(megabytes) MB; move some out"
        }
    }

    /// `hook.json: not JSON with an object "hooks"`.
    package var description: String {
        "\(file): \(message)"
    }
}
