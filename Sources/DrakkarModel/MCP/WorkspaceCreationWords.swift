#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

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
        let wanted = requested?.trimming(.whitespaces).lowercased() ?? ""
        let types = offered.map { $0.trimming(.whitespaces) }.filter { !$0.isEmpty }
        return types.first { $0.lowercased() == wanted } ?? types.first
    }

    /// Returns the name as a kebab-case slug of at most ``maxNameLength`` characters.
    ///
    /// A name without letters or digits takes its slug from the task, then ``fallbackName``.
    ///
    /// - Parameters:
    ///   - requested: The name the agent asked for.
    ///   - task: The task, whose slug stands in for a name without one.
    ///   - slug: Makes the slug of a text, at most so long.
    /// - Returns: The slug, ``fallbackName`` when neither text gives one.
    package static func name(_ requested: String, task: String, slug: (String, Int) -> String) -> String {
        for source in [requested, task] {
            let made = slug(source, maxNameLength)
            if !made.isEmpty { return made }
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

extension BranchName {
    /// Returns a lowercase ASCII slug of `title`, words joined by `-`, at most `maxLength` characters; a letter that
    /// is not ASCII parts words, as a space does.
    package static func asciiSlug(of title: String, maxLength: Int) -> String {
        var slug = ""
        for character in title.lowercased() {
            if character.isASCII, character.isLetter || character.isNumber {
                slug.append(character)
            } else if !slug.isEmpty, !slug.hasSuffix("-") {
                slug.append("-")
            }
        }
        if slug.count > maxLength {
            slug = String(slug.prefix(maxLength))
            // Cut at the last word boundary, unless that loses most of the slug.
            if let dash = slug.lastIndex(of: "-"), slug.distance(from: slug.startIndex, to: dash) >= maxLength / 2 {
                slug = String(slug[..<dash])
            }
        }
        while slug.hasSuffix("-") {
            slug.removeLast()
        }
        return slug
    }
}

/// Why a new child workspace cannot have the name its request asks for.
package enum ChildNameConflict: Sendable, Equatable {
    /// A workspace of that project goes by it, or one being created.
    case workspace(project: String)
    /// Another request of the same batch asks for it.
    case sameCall
    /// It is the main checkout's name in Drakkar's tools.
    case mainCheckout
    /// It is a `ws-N`, the kind of name Drakkar gives a workspace made without one.
    case numbered
    /// The branch it makes exists already in that project.
    case branch(String, project: String)

    /// One sentence for the agent that asked.
    package func message(for name: String) -> String {
        switch self {
        case .workspace(let project):
            "A workspace named \(name) already exists in \(project), and Drakkar's tools tell workspaces apart by "
                + "name. Pick another name."
        case .sameCall: "\(name) is asked for twice in this call; each workspace needs its own name."
        case .mainCheckout: "\(name) is the main checkout's name in Drakkar's tools. Pick another name."
        case .numbered:
            "\(name) is the kind of name Drakkar gives a workspace made without one. Pick a name that says what "
                + "the task is."
        case .branch(let branch, let project): "Branch \(branch) already exists in \(project). Pick another name."
        }
    }
}

/// What `create_workspaces` tells the agent that asks, the same from the Mac's window and from a server's host.
package enum WorkspaceCreationWords {
    /// Why no workspace is made: the user's Settings say agents may not create them.
    package static let creationOff = "Creating workspaces is turned off in Drakkar Settings."

    /// Why a server's host makes no workspace yet: no Mac told it whether its Settings allow it.
    package static let settingsNotTold =
        "Drakkar on this machine has not yet learned from the user's Mac whether agents may create workspaces: the "
        + "Mac tells it once Drakkar there connects to this machine. Ask the user to open Drakkar on the Mac, then try "
        + "again."

    /// Why a server's host makes no workspace of `project`: the Mac told it nothing of the project's settings.
    package static func projectSettingsNotTold(_ project: String) -> String {
        "Drakkar on this machine has not learned from the user's Mac the workspace settings of \(project): the Mac "
            + "tells them while the project is open in Drakkar there. Ask the user to open \(project) in Drakkar on the "
            + "Mac, then try again."
    }

    /// Why a call names one backlog task for two workspaces.
    package static func namedTwice(_ number: Int) -> String {
        "Task #\(number) is named by two tasks; give it to one."
    }

    /// The line that tells the caller its workspaces report back by themselves.
    package static let reportsNote =
        "Their agents' final reports come to you by themselves after you end your turn; you need not poll "
        + "workspace_status for them."

    /// The line that explains the statuses of workspaces still on their way to their agents.
    package static let inProgressNote =
        "setting_up: the worktree exists and its files are copied or its setup runs; its agent starts when that "
        + "ends. waiting_for_setup_approval: the user is asked to approve the setup first. "
        + "workspace_status tells how each one gets on."

    /// The line that says the new workspaces leave the uncommitted changes of `parent` behind.
    ///
    /// - Parameters:
    ///   - parent: The tools' name of the caller's workspace.
    ///   - paths: Its uncommitted files.
    ///   - head: The commit the new workspaces start from.
    /// - Returns: The line, naming at most three files.
    package static func leftBehind(_ parent: String, paths: [String], head: String) -> String {
        let shown = paths.prefix(listedFiles).joined(separator: ", ") + (paths.count > listedFiles ? "…" : "")
        let files = paths.count == 1 ? "1 file" : "\(paths.count) files"
        return "\(parent) had uncommitted changes in \(files) (\(shown)); new workspaces start "
            + "from commit \(head.prefix(7)) and don't include them."
    }

    private static let listedFiles = 3
}
