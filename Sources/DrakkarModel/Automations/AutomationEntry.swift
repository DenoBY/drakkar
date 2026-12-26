#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// One line of what Allow shows as running.
package struct AutomationRunItem: Sendable, Hashable, Codable {
    /// What the line is.
    package enum Kind: String, Sendable, Hashable, Codable {
        case agent
        /// The project the agent gets to read.
        case project
        case tool
        case runFirst = "run_first"
        case runAfter = "run_after"
        /// The connection whose secrets `Run after` gets.
        case secretFrom = "secret_from"
        /// A script in the folder other than the two above.
        case script
        /// What the agent runs as it loads a skill, or a skill's file too big to list that from.
        case command
    }

    package var kind: Kind
    package var value: String

    package init(kind: Kind, value: String) {
        self.kind = kind
        self.value = value
    }
}

/// A file that differs from the version last allowed.
package struct AutomationFileChange: Sendable, Hashable, Codable {
    /// How it differs.
    package enum Kind: Sendable, Hashable, Codable {
        case added
        /// Its content or its execute bit.
        case changed
        case removed
    }

    package var path: String
    package var kind: Kind

    package init(path: String, kind: Kind) {
        self.path = path
        self.kind = kind
    }
}

/// What an automation waiting for Allow asks to run.
package struct AutomationAllowRequest: Sendable, Hashable, Codable {
    /// One line of what will run.
    package struct Run: Sendable, Hashable, Codable {
        package var item: AutomationRunItem
        /// The version last allowed did not have it.
        package var isNew: Bool

        package init(item: AutomationRunItem, isNew: Bool) {
            self.item = item
            self.isNew = isNew
        }
    }

    /// The version shown, to give back to Allow.
    package var hash: String
    /// No version of this automation was allowed on this Mac: an agent made it or it was copied in.
    package var isNewAutomation: Bool
    /// The files that differ from the version last allowed, by path.
    package var changes: [AutomationFileChange]
    /// Everything that will run, in full.
    package var runs: [Run]
    /// What the version last allowed ran and this one does not.
    package var removedRuns: [AutomationRunItem]

    package init(
        hash: String,
        isNewAutomation: Bool,
        changes: [AutomationFileChange],
        runs: [Run],
        removedRuns: [AutomationRunItem] = []
    ) {
        self.hash = hash
        self.isNewAutomation = isNewAutomation
        self.changes = changes
        self.runs = runs
        self.removedRuns = removedRuns
    }
}

/// Whether an automation can run.
package enum AutomationStatus: Sendable, Hashable, Codable {
    /// It can run: the version on disk is the one allowed.
    case runnable
    /// Neither the old nor the new version runs until the user gives Allow.
    case waitsForAllow(AutomationAllowRequest)
    /// It cannot run and Allow would not help; the folder stays where it is.
    case broken(reason: String)
}

/// One folder under `automations/`, as its row in the list shows it.
package struct AutomationEntry: Sendable, Hashable, Codable {
    /// The folder's name, which identifies the row even when `automation.json` cannot be read.
    package var slug: String
    package var folder: URL
    /// The settings, `nil` when `automation.json` cannot be read.
    package var automation: Automation?
    package var status: AutomationStatus
    /// The folder's hash as read now, `nil` when part of it cannot be checked; a form gives it back to an edit.
    package var hash: String?
    /// The tick in the list.
    ///
    /// Only a schedule looks at it: `Run now` works without.
    package var isEnabled: Bool
    /// When the background program last started it, `nil` for never.
    package var lastRun: Date?
    /// When the tick was set, `nil` without a tick or from before this was kept.
    ///
    /// A schedule fires for nothing earlier, so a tick after a long time does not start a run for a firing the
    /// user turned off.
    package var enabledAt: Date?
    package var asked: AutomationAsked?

    package init(
        slug: String,
        folder: URL,
        automation: Automation?,
        status: AutomationStatus,
        hash: String?,
        isEnabled: Bool,
        lastRun: Date?,
        enabledAt: Date? = nil,
        asked: AutomationAsked? = nil
    ) {
        self.slug = slug
        self.folder = folder
        self.automation = automation
        self.status = status
        self.hash = hash
        self.isEnabled = isEnabled
        self.lastRun = lastRun
        self.enabledAt = enabledAt
        self.asked = asked
    }
}

/// What a check right before a step says.
package enum AutomationCheck: Sendable, Hashable, Codable {
    /// The step may go, with these settings, read from the bytes `hash` covers.
    case ready(automation: Automation, folder: URL, hash: String)
    /// The folder changed: this step does not go, and the automation waits for Allow.
    case waitsForAllow(AutomationAllowRequest)
    /// The step cannot go, for this reason.
    case refused(reason: String)
}

/// A change a Settings form makes to an automation's folder.
package enum AutomationFolderEdit: Sendable, Hashable, Codable {
    /// Writes `automation.json`; its `id` stays what it was.
    case settings(Automation)
    /// Writes the file `path`, with `executable` as asked or, for `nil`, as it was.
    case write(path: String, data: Data, executable: Bool? = nil)
    /// Moves the file or folder `path` to the Trash.
    case delete(path: String)
}

/// One file of an automation's folder, as the tree lists it.
package struct AutomationFileRow: Sendable, Hashable, Codable {
    /// Its path in the folder.
    package var path: String
    package var isExecutable: Bool

    package init(path: String, isExecutable: Bool) {
        self.path = path
        self.isExecutable = isExecutable
    }

    /// True for a file of `data/`, which runs write to and Allow does not cover.
    package var isData: Bool {
        PathKey.isStrictlyInside(path, AutomationHashParts.dataFolder)
    }
}

/// An automation moved to the Trash, to bring back.
package struct AutomationDeletion: Sendable, Hashable, Codable {
    /// The folder it had.
    package var slug: String
    /// The name it went by.
    package var name: String
    /// Where the Trash holds it.
    package var trashed: URL
    package var request: AutomationChangeRequest?

    package init(slug: String, name: String, trashed: URL, request: AutomationChangeRequest? = nil) {
        self.slug = slug
        self.name = name
        self.trashed = trashed
        self.request = request
    }
}

/// Why a change to an automation was not made.
package enum AutomationStoreError: Error, Sendable, Hashable, Codable, UserFacingError, CustomStringConvertible {
    case noSuchFolder(slug: String)
    /// The folder is no longer what the user was shown.
    case changedSince(slug: String)
    /// Allow cannot help, for this reason.
    case cannotAllow(reason: String)
    /// The change itself cannot be made, for this reason.
    case refused(reason: String)
    case writeFailed(path: String, reason: String)

    /// The reason in words for the person.
    package var description: String {
        switch self {
        case .noSuchFolder(let slug): "There's no automation in the folder \(slug)."
        case .changedSince(let slug): "\(slug) changed since you looked at it. Look again."
        case .cannotAllow(let reason), .refused(let reason): reason
        case .writeFailed(let path, let reason): "\(path) can't be written: \(reason)"
        }
    }

    /// The reason in words for an agent, which gets no path of Drakkar's data folder.
    package var agentSentence: String {
        if case .writeFailed(_, let reason) = self { return "Drakkar's data can't be written: \(reason)" }
        return description
    }
}

extension AutomationEntry {
    /// What the yellow block shows, `nil` when nothing waits.
    package var allowRequest: AutomationAllowRequest? {
        if case .waitsForAllow(let request) = status { return request }
        return nil
    }

    /// True when the version on disk is the one allowed.
    package var isRunnable: Bool {
        if case .runnable = status { return true }
        return false
    }

    /// The reason a row stays as it is and Allow would not help, `nil` for one that can run or be allowed.
    package var brokenReason: String? {
        if case .broken(let reason) = status { return reason }
        return nil
    }

    /// The name the row goes by.
    package var displayName: String {
        automation?.name ?? slug
    }

    /// The names no other automation may take: its own, and the one an agent asks to give it.
    package var names: [String] {
        [displayName] + (asked.map { $0.automation.name == displayName ? [] : [$0.automation.name] } ?? [])
    }
}
