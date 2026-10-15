import Foundation

/// Names of the workspaces an agent asks for: the branch type, the name and a free variant of it.
package enum ChildWorkspaceNaming {
    /// The longest name an agent's workspace gets before a `-2` suffix.
    package static let maxNameLength = 40
    /// The name used when neither the requested name nor the task has letters or digits.
    package static let fallbackName = "task"
    /// How many numbered names ``freeName(_:taken:)`` tries before it gives up.
    private static let freeNameAttempts = 1000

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

    /// Returns `name` when it is free, else the first of `name-2`, `name-3`… that is.
    ///
    /// - Parameters:
    ///   - name: The wanted name.
    ///   - taken: True for a name that is in use.
    /// - Returns: A free name; after a thousand taken ones, the last one tried.
    package static func freeName(_ name: String, taken: (String) -> Bool) -> String {
        guard taken(name) else { return name }
        var candidate = name
        for number in 2..<(freeNameAttempts + 2) {
            candidate = "\(name)-\(number)"
            if !taken(candidate) { return candidate }
        }
        return candidate
    }
}
