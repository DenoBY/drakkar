import DrakkarModel
import Foundation

extension Settings {
    enum CodingKeys: String, CodingKey {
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

    /// The key of an agent's status line mode in the settings file: `claudeStatusLine`; the status line
    /// proxy reads it too.
    package static func statusLineKey(of agent: AgentKind) -> String {
        agent.rawValue + "StatusLine"
    }

    /// Decodes settings written by any version of Drakkar.
    ///
    /// A missing key, a value of the wrong type or an unknown enum case falls back to the default,
    /// so a settings file from an older or newer version never resets every other setting.
    ///
    /// - Throws: `DecodingError` only when the data is not a JSON object.
    package init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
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
            values.update(&notifications, .notifications)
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
        values.update(&scratch, .scratch)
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
        values.update(&agentProxy, .agentProxy)
        let agentValues = try decoder.container(keyedBy: AnyKey.self)
        for agent in AgentKind.agents {
            // An explicit `null` reads as absent: the agent is looked up, and its line not chosen yet.
            let pathKey = AnyKey(stringValue: Self.pathKey(of: agent))
            if let path = try? agentValues.decodeIfPresent(String.self, forKey: pathKey) {
                agentPaths[agent] = path
            }
            let modeKey = AnyKey(stringValue: Self.statusLineKey(of: agent))
            if let stored = try? agentValues.decodeIfPresent(String.self, forKey: modeKey),
                let mode = StatusLineMode(stored: stored)
            {
                statusLines[agent] = mode
            }
        }
    }

    /// Encodes the settings; an agent's path and status line mode go under keys named after it.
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
            try agentValues.encodeIfPresent(
                statusLines[agent],
                forKey: AnyKey(stringValue: Self.statusLineKey(of: agent))
            )
        }
    }
}

extension KeyedDecodingContainer where Key == Settings.CodingKeys {
    /// Replaces `value` with the decoded one when the key holds a value of the right type.
    fileprivate func update<T: Decodable>(_ value: inout T, _ key: Key) {
        // A bad value keeps the default: one broken setting must not cost the others.
        if let decoded = try? decodeIfPresent(T.self, forKey: key) {
            value = decoded
        }
    }

    /// Replaces an optional `value`; an explicit `null` clears it.
    fileprivate func update<T: Decodable>(_ value: inout T?, _ key: Key) {
        guard contains(key) else { return }
        if (try? decodeNil(forKey: key)) == true {
            value = nil
        } else if let decoded = try? decode(T.self, forKey: key) {
            value = decoded
        }
    }
}
