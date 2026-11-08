import DrakkarModel
import Foundation

/// Names of the workspaces an agent asks for: the branch type and the name.
package enum ChildWorkspaceNaming {
    /// The longest name an agent's workspace gets.
    package static let maxNameLength = 40
    /// The name used when neither the requested name nor the task has letters or digits.
    package static let fallbackName = "task"

    /// Returns the branch type to use: the requested one when it is offered, else the first offered.
    ///
    /// - Parameters:
    ///   - requested: The type the agent asked for, such as `feature`; compared without case.
    ///   - offered: The types in Settings, in their order.
    /// - Returns: The offered spelling of the type; `nil` when Settings offer none.
    package static func branchType(_ requested: String?, offered: [String]) -> String? {
        let wanted = requested?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        let types = offered.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return types.first { $0.lowercased() == wanted } ?? types.first
    }

    /// Returns the name as a kebab-case slug of at most ``maxNameLength`` characters.
    ///
    /// A name without letters or digits takes its slug from the task, then ``fallbackName``.
    package static func name(_ requested: String, task: String) -> String {
        for source in [requested, task] {
            let slug = BranchName.slug(from: source, maxLength: maxNameLength)
            if !slug.isEmpty { return slug }
        }
        return fallbackName
    }

    /// True for `ws-4` and the like: the names Drakkar gives workspaces made without one, which a later
    /// one may take, so an agent's workspace never goes by one.
    package static func isNumbered(_ name: String) -> Bool {
        let lowered = name.lowercased()
        guard lowered.hasPrefix("ws-") else { return false }
        let number = lowered.dropFirst(3)
        return !number.isEmpty && number.allSatisfy(\.isASCII) && number.allSatisfy(\.isNumber)
    }
}
