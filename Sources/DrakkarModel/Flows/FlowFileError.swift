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
        case noHeader
        case unclosedHeader
        /// Line `number` of the file is not `key: value`.
        case malformedLine(number: Int, text: String)
        /// A key this kind of line does not have.
        case unknownKey(key: String, kind: String)
        case duplicateKey(String)
        case missingKey(String)
        /// A value outside the key's list, such as model `opuss`.
        case unknownValue(key: String, value: String)
        /// A flag that is neither `true` nor `false`.
        case notBoolean(key: String, value: String)
        case invalidTimeLimit(String)
        /// A name that must be kebab-case is not.
        case invalidName(key: String, value: String)
        /// `role` given to a finish check that does not hand work to a role.
        case roleWithoutHandTo
        /// Text below the header of a line that takes none.
        case unexpectedBody(kind: String)
        case invalidHookJSON
        case invalidManifest(String)
        /// A set in `flow.json` that is left out, such as one without an id; the rest of the file is read.
        case invalidSet(String)
        /// `set` in a line that cannot be in a set of its own: a plugin, or a "when the role finishes"
        /// line, which is in its role's set.
        case setNotAllowed(kind: String)
        /// A `SKILL.md` in a line's folder that is not a skill: only a skill is a folder.
        case notSkillInFolder(kind: String)
        /// A skill folder with more than `files` files or `megabytes` MB besides `SKILL.md`.
        case skillFolderTooBig(files: Int, megabytes: Int)
    }

    /// The file name, such as `reviewer.md`.
    package var file: String
    package var problem: Problem

    package init(file: String, problem: Problem) {
        self.file = file
        self.problem = problem
    }

    /// The problem in one phrase, such as `unknown model "opuss"`.
    package var message: String {
        switch problem {
        case .unreadable(let reason): "cannot be read: \(reason)"
        case .notText: "not UTF-8 text"
        case .noHeader: "must start with a --- header"
        case .unclosedHeader: "the header has no closing ---"
        case .malformedLine(let number, let text): "line \(number) is not \"key: value\": \(text)"
        case .unknownKey(let key, let kind): "unknown key \"\(key)\" for kind \(kind)"
        case .duplicateKey(let key): "\"\(key)\" is set twice"
        case .missingKey(let key): "missing \"\(key)\""
        case .unknownValue(let key, let value): "unknown \(Self.spoken(key)) \"\(value)\""
        case .notBoolean(let key, let value): "\(key) must be true or false, not \"\(value)\""
        case .invalidTimeLimit(let value):
            "time limit \"\(value)\" is not a whole number of seconds from 1 to \(FlowLine.maxTimeLimit.components.seconds)"
        case .invalidName(let key, let value): "\(Self.spoken(key)) \"\(value)\" is not kebab-case, like my-name"
        case .roleWithoutHandTo: "\"role\" is only for action hand-to"
        case .unexpectedBody(let kind): "a \(kind) line takes no text below the header"
        case .invalidHookJSON: "the text below the header is not a JSON object"
        case .invalidManifest(let reason): reason
        case .invalidSet(let reason): reason
        case .setNotAllowed(let kind):
            kind == "role-done"
                ? "a role-done line is in its role's set, so it takes no \"set\""
                : "a \(kind) line takes no \"set\""
        case .notSkillInFolder(let kind): "a folder holds a skill, so its SKILL.md must be kind skill, not \(kind)"
        case .skillFolderTooBig(let files, let megabytes):
            "the skill folder holds more than \(files) files or \(megabytes) MB; move some out"
        }
    }

    /// `reviewer.md: unknown model "opuss"`.
    package var description: String {
        "\(file): \(message)"
    }

    private static func spoken(_ key: String) -> String {
        key.replacing("-", with: " ")
    }
}
