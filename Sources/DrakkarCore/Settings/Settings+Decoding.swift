import DrakkarModel
import Foundation

extension Settings {
    enum CodingKeys: String, CodingKey, CaseIterable {
        case onStart, askBeforeQuitWhileWorking, askBeforeClosingRunningPane, askBeforeClosingWorkingAgent
        case closingSwitchesSplit
        case checkForUpdates, keepAwakeWhileWorking
        case interfaceFontSize, terminalFont, terminalFontSize
        case shell, scrollbackLines, cursor, optionKey, copyOnSelect
        case notifications, dockBadge
        // Read from files of older versions, never written.
        case notifyWhenNeedsYou, notifyWhenFinished
        // The status bar's parts keep the key of the status line they were the parts of.
        case statusBarParts = "statusLineSegments"
        case defaultFlow, scratch
        case worktreesFolder, branchPrefix, branchTypes, deleteBranchWhenMerged, fetchIntervalMinutes
        case agentsCanCreateWorkspaces
        case reviewOpenMode, autosave, updateReferencesOnRename, shortcutsFollowKeyPosition
        case keymap, excludedFolders
        case agentProxy
    }

    /// The key of an agent's program path in the settings file: `claudePath`.
    package static func pathKey(of agent: AgentKind) -> String {
        agent.rawValue + "Path"
    }

    /// Decodes settings written by any version of Drakkar.
    ///
    /// A missing key, a value of the wrong type or an unknown enum case falls back to the default,
    /// so a settings file from an older or newer version never resets every other setting.
    ///
    /// - Throws: `DecodingError` only when the data is not a JSON object.
    package init(from decoder: any Decoder) throws {
        try self.init(from: decoder, noting: nil)
    }

    /// Decodes settings written by any version of Drakkar, noting in `unread` each known key whose value it could
    /// not read whole.
    init(from decoder: any Decoder, noting unread: UnreadSettingKeys?) throws {
        let values = SettingsValues(container: try decoder.container(keyedBy: CodingKeys.self), unread: unread)
        self.init()
        values.update(&onStart, .onStart)
        values.update(&askBeforeQuitWhileWorking, .askBeforeQuitWhileWorking)
        values.update(&askBeforeClosingRunningPane, .askBeforeClosingRunningPane)
        var split = false
        values.update(&split, .closingSwitchesSplit)
        if split {
            values.update(&askBeforeClosingWorkingAgent, .askBeforeClosingWorkingAgent)
        } else {
            // Older versions had one switch, and only the agent's question used it: Close tab
            // keeps its value, and Close pane, whose question never showed, starts on once.
            askBeforeClosingWorkingAgent = askBeforeClosingRunningPane
            askBeforeClosingRunningPane = true
        }
        values.update(&checkForUpdates, .checkForUpdates)
        values.update(&keepAwakeWhileWorking, .keepAwakeWhileWorking)
        values.update(&interfaceFontSize, .interfaceFontSize)
        values.update(&terminalFont, .terminalFont)
        values.update(&terminalFontSize, .terminalFontSize)
        values.update(&shell, .shell)
        values.update(&scrollbackLines, .scrollbackLines)
        values.update(&cursor, .cursor)
        values.update(&optionKey, .optionKey)
        values.update(&copyOnSelect, .copyOnSelect)
        if values.contains(.notifications) {
            values.updateWhole(&notifications, .notifications)
        } else {
            // Older versions had one switch per category for the window and macOS together.
            var needsYou = true
            values.update(&needsYou, .notifyWhenNeedsYou)
            notifications.setShown(needsYou, for: .needsYou)
            var finished = true
            values.update(&finished, .notifyWhenFinished)
            notifications.setShown(finished, for: .finished)
        }
        values.update(&dockBadge, .dockBadge)
        values.update(&statusBarParts, .statusBarParts)
        values.update(&defaultFlow, .defaultFlow)
        values.updateWhole(&scratch, .scratch)
        values.update(&worktreesFolder, .worktreesFolder)
        // The old default moves to the new root; workspaces already in it stay and keep working.
        if worktreesFolder.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) == Self.oldDefaultWorktreesFolder {
            worktreesFolder = WorktreeLocation.defaultRoot
        }
        values.update(&branchPrefix, .branchPrefix)
        values.update(&branchTypes, .branchTypes)
        // A list the user never edited follows the current default; an edited one is kept as is.
        if branchTypes == BranchName.oldDefaultTypes {
            branchTypes = BranchName.defaultTypes
        }
        values.update(&deleteBranchWhenMerged, .deleteBranchWhenMerged)
        values.update(&fetchIntervalMinutes, .fetchIntervalMinutes)
        values.update(&agentsCanCreateWorkspaces, .agentsCanCreateWorkspaces)
        values.update(&reviewOpenMode, .reviewOpenMode)
        values.update(&autosave, .autosave)
        values.update(&updateReferencesOnRename, .updateReferencesOnRename)
        values.update(&shortcutsFollowKeyPosition, .shortcutsFollowKeyPosition)
        values.update(&keymap, .keymap)
        values.update(&excludedFolders, .excludedFolders)
        values.updateWhole(&agentProxy, .agentProxy)
        let agentValues = try decoder.container(keyedBy: AnyKey.self)
        for agent in AgentKind.agents {
            // An explicit `null` reads as absent: the agent is looked up.
            let pathKey = AnyKey(stringValue: Self.pathKey(of: agent))
            if let path = try? agentValues.decodeIfPresent(String.self, forKey: pathKey) {
                agentPaths[agent] = path
            }
        }
    }

    /// Encodes the settings; an agent's path goes under a key named after it.
    package func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(onStart, forKey: .onStart)
        try values.encode(askBeforeQuitWhileWorking, forKey: .askBeforeQuitWhileWorking)
        try values.encode(askBeforeClosingRunningPane, forKey: .askBeforeClosingRunningPane)
        try values.encode(askBeforeClosingWorkingAgent, forKey: .askBeforeClosingWorkingAgent)
        try values.encode(closingSwitchesSplit, forKey: .closingSwitchesSplit)
        try values.encode(checkForUpdates, forKey: .checkForUpdates)
        try values.encode(keepAwakeWhileWorking, forKey: .keepAwakeWhileWorking)
        try values.encode(interfaceFontSize, forKey: .interfaceFontSize)
        try values.encode(terminalFont, forKey: .terminalFont)
        try values.encode(terminalFontSize, forKey: .terminalFontSize)
        try values.encodeIfPresent(shell, forKey: .shell)
        try values.encode(scrollbackLines, forKey: .scrollbackLines)
        try values.encode(cursor, forKey: .cursor)
        try values.encode(optionKey, forKey: .optionKey)
        try values.encode(copyOnSelect, forKey: .copyOnSelect)
        try values.encode(notifications, forKey: .notifications)
        try values.encode(dockBadge, forKey: .dockBadge)
        try values.encode(statusBarParts, forKey: .statusBarParts)
        try values.encode(defaultFlow, forKey: .defaultFlow)
        try values.encode(scratch, forKey: .scratch)
        try values.encode(worktreesFolder, forKey: .worktreesFolder)
        try values.encode(branchPrefix, forKey: .branchPrefix)
        try values.encode(branchTypes, forKey: .branchTypes)
        try values.encode(deleteBranchWhenMerged, forKey: .deleteBranchWhenMerged)
        try values.encode(fetchIntervalMinutes, forKey: .fetchIntervalMinutes)
        try values.encode(agentsCanCreateWorkspaces, forKey: .agentsCanCreateWorkspaces)
        try values.encode(reviewOpenMode, forKey: .reviewOpenMode)
        try values.encode(autosave, forKey: .autosave)
        try values.encode(updateReferencesOnRename, forKey: .updateReferencesOnRename)
        try values.encode(shortcutsFollowKeyPosition, forKey: .shortcutsFollowKeyPosition)
        try values.encode(keymap, forKey: .keymap)
        try values.encode(excludedFolders, forKey: .excludedFolders)
        try values.encodeIfPresent(agentProxy, forKey: .agentProxy)
        var agentValues = encoder.container(keyedBy: AnyKey.self)
        for agent in AgentKind.agents {
            try agentValues.encodeIfPresent(agentPaths[agent], forKey: AnyKey(stringValue: Self.pathKey(of: agent)))
        }
    }
}

/// The known keys of a settings file whose values this version could not read whole, collected while it decodes them.
final class UnreadSettingKeys {
    private(set) var keys: Set<String> = []

    fileprivate func note(_ key: Settings.CodingKeys) {
        keys.insert(key.stringValue)
    }
}

/// The keys of a settings file as ``Settings`` reads them.
private struct SettingsValues {
    let container: KeyedDecodingContainer<Settings.CodingKeys>
    let unread: UnreadSettingKeys?

    func contains(_ key: Settings.CodingKeys) -> Bool {
        container.contains(key)
    }

    /// Replaces `value` with the decoded one when the key holds a value of the right type.
    func update<T: Decodable>(_ value: inout T, _ key: Settings.CodingKeys) {
        // A bad value keeps the default: one broken setting must not cost the others.
        do {
            if let decoded = try container.decodeIfPresent(T.self, forKey: key) {
                value = decoded
            }
        } catch {
            unread?.note(key)
        }
    }

    /// Replaces a setting made of several members as `update` does, noting the key unread when the file holds more than
    /// the value read keeps: a member or a case of a newer version, which writing the setting back would erase.
    func updateWhole<T: Codable>(_ value: inout T, _ key: Settings.CodingKeys) {
        update(&value, key)
        noteIfReadInPart(value, key)
    }

    /// Replaces an optional setting made of several members as the non-optional `updateWhole` does.
    func updateWhole<T: Codable>(_ value: inout T?, _ key: Settings.CodingKeys) {
        update(&value, key)
        noteIfReadInPart(value, key)
    }

    private func noteIfReadInPart(_ value: (some Encodable)?, _ key: Settings.CodingKeys) {
        guard let unread, let value, let held = try? container.decodeIfPresent(JSONValue.self, forKey: key),
            let read = try? JSONValue(encoding: value), !held.isKept(in: read)
        else { return }
        unread.note(key)
    }

    /// Replaces an optional `value`; an explicit `null` clears it.
    func update<T: Decodable>(_ value: inout T?, _ key: Settings.CodingKeys) {
        guard container.contains(key) else { return }
        if (try? container.decodeNil(forKey: key)) == true {
            value = nil
            return
        }
        do {
            value = try container.decode(T.self, forKey: key)
        } catch {
            unread?.note(key)
        }
    }
}

extension JSONValue {
    /// True when `written` keeps all of this value: each member of an object, recursively; it may add its own.
    fileprivate func isKept(in written: JSONValue) -> Bool {
        guard case .object(let members) = self, case .object(let writtenMembers) = written else {
            return self == written
        }
        return members.allSatisfy { key, member in writtenMembers[key].map(member.isKept(in:)) ?? false }
    }
}
