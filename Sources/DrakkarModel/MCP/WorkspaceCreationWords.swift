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

    private static let mostNumbers = 20

    package static func numbered(_ name: String, isFree: (String) -> Bool) -> String {
        let base = String(name.prefix(maxNameLength - 3))
        return isFree(name) ? name : (2...mostNumbers).lazy.map { "\(base)-\($0)" }.first(where: isFree) ?? name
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

/// What holds the names and branches of new child workspaces in one project a child goes to.
package struct ChildNameHolders {
    /// The project's name, which a refusal names.
    package var project: String
    /// The names, lowercased, its workspaces go by in Drakkar's tools, those being made among them.
    package var names: Set<String>
    /// Its local branches, with those of the workspaces being made.
    package var branches: Set<String>
    /// The deleted workspace whose worktree, waiting in the trash, holds a branch.
    package var trashed: (String) -> TrashedBranchHolder?

    package init(
        project: String,
        names: Set<String>,
        branches: Set<String>,
        trashed: @escaping (String) -> TrashedBranchHolder? = { _ in nil }
    ) {
        self.project = project
        self.names = names
        self.branches = branches
        self.trashed = trashed
    }
}

extension ChildWorkspaceNaming {
    /// The main checkout's name in Drakkar's tools.
    package static let mainCheckoutName = "main"

    /// Returns why `name`, with its branch `branch`, cannot be a new child's, checked in this order: the main
    /// checkout's name, a numbered name, a name the call asks for already, a workspace's name in any of `projects`,
    /// then the branch, in the trash or not, in each of `projects` in turn.
    ///
    /// - Parameters:
    ///   - name: The child's name.
    ///   - branch: Its branch, `type/name`.
    ///   - chosen: The names, lowercased, the call's earlier children got.
    ///   - projects: The projects the child goes to, the one that holds its name first.
    /// - Returns: The conflict; `nil` when the name and branch are free.
    package static func conflict(
        _ name: String,
        branch: String,
        chosen: Set<String>,
        in projects: [ChildNameHolders]
    ) -> ChildNameConflict? {
        let key = name.lowercased()
        if key == mainCheckoutName { return .mainCheckout }
        if isNumbered(name) { return .numbered }
        if chosen.contains(key) { return .sameCall }
        if let holding = projects.first(where: { $0.names.contains(key) }) {
            return .workspace(project: holding.project)
        }
        for project in projects {
            if let holder = project.trashed(branch) {
                return .trashedBranch(branch, project: project.project, holder: holder)
            }
            if project.branches.contains(branch) { return .branch(branch, project: project.project) }
        }
        return nil
    }

    /// Returns whether the base `ref` a task asks for is a project's main checkout.
    ///
    /// - Parameters:
    ///   - ref: The base the task names.
    ///   - mainBranch: The branch of the main checkout; `nil` while detached.
    ///   - branches: The project's local branches.
    /// - Returns: True for the main checkout's branch by name, and for `main` while the project has no branch so named.
    package static func readsMainCheckout(_ ref: String, mainBranch: String?, branches: Set<String>) -> Bool {
        ref == mainBranch || (ref == mainCheckoutName && !branches.contains(ref))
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
    /// The branch it makes belongs to a workspace deleted moments ago, which waits in the trash.
    case trashedBranch(String, project: String, holder: TrashedBranchHolder)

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
        case .branch(let branch, let project):
            "\(BranchNameRefusal.taken(branch, in: project).sentence) Pick another name."
        case .trashedBranch(let branch, let project, let holder):
            "Branch \(branch) in \(project) belongs to workspace \(holder.workspace), deleted moments ago"
                + holder.waitWords(name: name)
                + " Leave the branch to Drakkar: deleting it yourself would take away the user's Undo."
        }
    }
}

/// The deleted workspace whose worktree, waiting in the trash, still holds a branch.
package struct TrashedBranchHolder: Sendable, Equatable {
    /// The name the workspace went by.
    package var workspace: String
    /// How long the user's Undo of its Delete lasts still; `nil` once it is over and the trash is being erased.
    package var undoLeft: Duration?

    package init(workspace: String, undoLeft: Duration?) {
        self.workspace = workspace
        self.undoLeft = undoLeft
    }

    /// When the branch is free, for the workspace `name` asked for.
    fileprivate func waitWords(name: String) -> String {
        guard let undoLeft else {
            return "; Drakkar is erasing it from the trash now. Create \(name) again shortly, or pick another name."
        }
        let (whole, part) = undoLeft.components
        let seconds = max(1, Int(whole) + (part > 0 ? 1 : 0))
        let span = plural(seconds, "more second")
        return " and kept in the trash for the user's Undo for \(span); create \(name) again after that, or pick "
            + "another name."
    }
}

/// What `create_workspaces` tells the agent that asks, the same from the Mac's window and from a server's host.
package enum WorkspaceCreationWords {
    package static func unavailable(_ agent: any AgentDefinition, _ reason: AgentUnavailable) -> String {
        let why =
            switch reason {
            case .notInstalled: "\(agent.productName) is not installed on this machine"
            case .notSignedIn: "\(agent.productName) is not signed in on this machine (`\(agent.signInCommand)`)"
            case .tooOld: "\(agent.productName) on this machine is too old for Drakkar (`\(agent.updateCommand)`)"
            }
        return "\(why), so no workspace was created. Tell the user, or omit agent to give the tasks to your own."
    }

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

    /// Why the agent of `caller`, a worktree that is no workspace, such as an agent's copy, makes no workspace.
    package static func notWorkspace(_ caller: String) -> String {
        "\(caller) is not a workspace: workspaces are made from the main checkout or a workspace."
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
        let files = plural(paths.count, "file")
        return "\(parent) had uncommitted changes in \(files) (\(shown)); new workspaces start "
            + "from commit \(head.prefix(7)) and don't include them."
    }

    private static let listedFiles = 3

    /// The line that says the workspaces just made of `project` are not set up and what they did not get.
    ///
    /// - Parameters:
    ///   - project: The project's name.
    ///   - notCopied: What its new workspaces did not get.
    ///   - inFolder: True for a project of a folder of several repositories, whose settings the agent saves by naming
    ///     it.
    /// - Returns: The line.
    package static func notSetUp(_ project: String, notCopied: [NotCopiedEntry], inFolder: Bool) -> String {
        let listed = notCopied.map { entry in entry.bytes.map { "\(entry.name) (\(fileSize($0)))" } ?? entry.name }
        let missing = listed.isEmpty ? "" : "; not copied: " + listed.joined(separator: ", ")
        let ask = inFolder ? "save_workspace_settings and project \(project)" : "save_workspace_settings"
        return "Workspaces of \(project) aren't set up: they get only the branch and synced files\(missing). "
            + "The user sets them up in Drakkar's Workspace settings, or asks you to with \(ask)."
    }

    /// `bytes` as the Mac writes a file's size in English: decimal units, whole bytes and kB, one decimal of a MB and
    /// two of larger units, halves to the even digit, such as `6 bytes`, `133 kB`, `1.5 MB`.
    static func fileSize(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "Zero kB" }
        if bytes < 1000 { return plural(Int(bytes), "byte") }
        // Each unit with the power of ten its decimals take.
        let units: [(name: String, scale: Int64)] = [("kB", 1), ("MB", 10), ("GB", 100), ("TB", 100), ("PB", 100)]
        var divisor: Int64 = 1
        for (index, unit) in units.enumerated() {
            divisor *= 1000
            let (whole, rest) = (bytes / divisor * unit.scale, bytes % divisor * unit.scale)
            var scaled = whole + rest / divisor
            let remainder = rest % divisor
            if remainder * 2 > divisor || (remainder * 2 == divisor && !scaled.isMultiple(of: 2)) { scaled += 1 }
            if scaled < 1000 * unit.scale || index == units.count - 1 {
                return number(scaled, scale: unit.scale) + " " + unit.name
            }
        }
        return "\(bytes) bytes"
    }

    /// `scaled` divided by `scale`, a power of ten, with its decimals' trailing zeros left out.
    private static func number(_ scaled: Int64, scale: Int64) -> String {
        let whole = scaled / scale
        var fraction = scale > 1 ? String(scaled % scale) : ""
        while fraction.count < String(scale).count - 1 { fraction = "0" + fraction }
        while fraction.hasSuffix("0") { fraction.removeLast() }
        return fraction.isEmpty ? "\(whole)" : "\(whole).\(fraction)"
    }
}

/// What a creation git or the disk refused says: the window's error card shows it in two parts, an agent reads it in
/// one line.
package struct CreationFailureWords: Sendable, Hashable {
    /// One sentence for people: what happened and that nothing was left behind.
    package var explanation: String
    /// What git or the disk said, shown in mono; `nil` when the explanation says it all.
    package var gitMessage: String?
    /// True when the name or its branch was refused.
    ///
    /// Taken, checked out in another folder, or not a usable name: only another name helps.
    package var refusesName = true

    /// Words for a failed creation.
    ///
    /// - Parameters:
    ///   - error: The creation's error, `nil` for one that is no `WorktreeError`.
    ///   - message: The error's own words, such as git's sentence.
    package init(_ error: WorktreeError?, message: String) {
        switch error {
        case .nameTaken?:
            explanation = "A workspace with this name exists. Nothing was created."
        case .branchTaken(let branch)?:
            explanation = "\(BranchNameRefusal.taken(branch).sentence) Nothing was created."
        case .invalidBranch(let branch)?:
            explanation = "\(BranchNameRefusal.invalid(branch).sentence) Nothing was created."
        case .unanswered(let mayHaveRun)?:
            explanation =
                mayHaveRun
                ? "The result is unknown — check the sidebar before trying again."
                : "Not connected. Nothing was created."
            refusesName = false
        case .fileOperationFailed(_, let reason)?:
            gitMessage = reason
            explanation = "The folder could not be made. Nothing was created."
            refusesName = false
        default:
            gitMessage = message
            // Git says only in words that the branch or the folder is someone else's.
            if message.contains("already checked out") || message.contains("already used by worktree") {
                explanation = "The branch is in use by another folder. Nothing was created."
            } else if message.contains("already exists") {
                explanation = "Git found the branch or the folder there already. Nothing was created."
            } else {
                explanation = "Git refused to create it. Nothing was created."
                refusesName = false
            }
        }
    }

    /// Words for a failed creation of a workspace of several repositories: which project refused, and what it left.
    ///
    /// - Parameters:
    ///   - failure: How the creation failed.
    ///   - root: The folder of several repositories.
    ///   - message: The error's own words, such as git's sentence.
    package init(_ failure: GroupCreationError, root: URL, message: String) {
        self.init(failure.error, message: message)
        if case .needsWorkspaceRoot = failure.error {
            explanation =
                "Workspaces of several projects go in the workspace Location, which is inside the repository now. "
                + "Nothing was created."
            return
        }
        let refusing = failure.project.standardizedFileURL.lastPathComponent
        gitMessage = gitMessage.map { "\(refusing): \($0)" }
        let kept = failure.leftBehind.compactMap(\.worktree)
        if !kept.isEmpty {
            let owners = kept.map(\.lastPathComponent).joined(separator: ", ")
            explanation =
                "\(refusing) refused, and \(owners) could not be removed. It is left as an ordinary workspace."
        } else if PathKey.normalized(failure.project) != PathKey.normalized(root) {
            explanation = "\(refusing): \(explanation)"
        }
    }

    /// The words in one line, as an agent reads them.
    package var sentence: String {
        [explanation, gitMessage].compactMap(\.self).joined(separator: " ")
    }

    /// What an agent reads of a creation that failed once its worktree was added: nothing takes the worktree back
    /// then, so the card's "Nothing was created." would be false.
    ///
    /// - Parameters:
    ///   - path: The worktree's folder.
    ///   - cause: What git, the disk or the machine said; `nil` when how the creation ended never came back.
    /// - Returns: The sentence.
    package static func failedAfterAdd(at path: String, cause: String?) -> String {
        let added = "Its worktree was added at \(path) and was not taken back"
        guard let cause else { return added + "; how the rest of its creation ended is unknown." }
        return added + ", but the rest of its creation failed: \(cause)"
    }
}
