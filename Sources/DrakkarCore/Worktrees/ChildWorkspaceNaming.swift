import DrakkarModel
import Foundation

extension ChildWorkspaceNaming {
    /// Returns the name as a kebab-case slug of at most ``maxNameLength`` characters, other scripts transliterated.
    ///
    /// A name without letters or digits takes its slug from the task, then ``fallbackName``.
    package static func name(_ requested: String, task: String) -> String {
        name(requested, task: task) { BranchName.slug(from: $0, maxLength: $1) }
    }
}
