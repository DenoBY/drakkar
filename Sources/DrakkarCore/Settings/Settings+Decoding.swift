import DrakkarModel
import Foundation

extension Settings {
    enum CodingKeys: String, CodingKey, CaseIterable {
        case onStart, askBeforeQuitWhileWorking, askBeforeClosingRunningPane, askBeforeClosingWorkingAgent
        case checkForUpdates, keepAwakeWhileWorking, keepAwakeOnBattery
        case interfaceFontSize, terminalFont, terminalFontSize
        case shell, scrollbackLines, cursor, optionKey, copyOnSelect
        case chosenMainAgent = "mainAgent"
        case notifications, dockBadge
        // The status bar's parts keep the key of the status line they were the parts of.
        case statusBarParts = "statusLineSegments"
        case defaultFlow, scratch
        case worktreesFolder, branchTypes, deleteBranchWhenMerged, fetchIntervalMinutes
        case agentsCanCreateWorkspaces
        case reviewOpenMode, autosave, updateReferencesOnRename, shortcutsFollowKeyPosition
        case keymap, excludedFolders
        case agentProxy, askModels
    }

    /// The key of an agent's program path in the settings file: `claudePath`.
    package static func pathKey(of agent: AgentKind) -> String {
        agent.rawValue + "Path"
    }

    /// Decodes settings written by any version of Drakkar.
    ///
    /// A missing key, a value of the wrong type or an unknown enum case falls back to the default,
    /// so a settings file from an older version, or one edited by hand, never resets every other setting.
    ///
    /// - Throws: `DecodingError` only when the data is not a JSON object.
    package init(from decoder: any Decoder) throws {
        let values = SettingsValues(container: try decoder.container(keyedBy: CodingKeys.self))
        self.init()
        values.update(&onStart, .onStart)
        values.update(&askBeforeQuitWhileWorking, .askBeforeQuitWhileWorking)
        values.update(&askBeforeClosingRunningPane, .askBeforeClosingRunningPane)
        values.update(&askBeforeClosingWorkingAgent, .askBeforeClosingWorkingAgent)
        values.update(&checkForUpdates, .checkForUpdates)
        values.update(&keepAwakeWhileWorking, .keepAwakeWhileWorking)
        values.update(&keepAwakeOnBattery, .keepAwakeOnBattery)
        values.update(&interfaceFontSize, .interfaceFontSize)
        values.update(&terminalFont, .terminalFont)
        values.update(&terminalFontSize, .terminalFontSize)
        values.update(&shell, .shell)
        values.update(&scrollbackLines, .scrollbackLines)
        values.update(&cursor, .cursor)
        values.update(&optionKey, .optionKey)
        values.update(&copyOnSelect, .copyOnSelect)
        values.update(&chosenMainAgent, .chosenMainAgent)
        if let chosen = chosenMainAgent, !AgentKind.offered.contains(chosen) { chosenMainAgent = nil }
        values.update(&notifications, .notifications)
        values.update(&dockBadge, .dockBadge)
        values.update(&statusBarParts, .statusBarParts)
        values.update(&defaultFlow, .defaultFlow)
        values.update(&scratch, .scratch)
        values.update(&worktreesFolder, .worktreesFolder)
        values.update(&branchTypes, .branchTypes)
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
        var askModelsByName: [String: String] = [:]
        values.update(&askModelsByName, .askModels)
        for agent in AgentKind.agents { askModels[agent] = askModelsByName[agent.rawValue] }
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
        try values.encode(checkForUpdates, forKey: .checkForUpdates)
        try values.encode(keepAwakeWhileWorking, forKey: .keepAwakeWhileWorking)
        try values.encode(keepAwakeOnBattery, forKey: .keepAwakeOnBattery)
        try values.encode(interfaceFontSize, forKey: .interfaceFontSize)
        try values.encode(terminalFont, forKey: .terminalFont)
        try values.encode(terminalFontSize, forKey: .terminalFontSize)
        try values.encodeIfPresent(shell, forKey: .shell)
        try values.encode(scrollbackLines, forKey: .scrollbackLines)
        try values.encode(cursor, forKey: .cursor)
        try values.encode(optionKey, forKey: .optionKey)
        try values.encode(copyOnSelect, forKey: .copyOnSelect)
        try values.encodeIfPresent(chosenMainAgent, forKey: .chosenMainAgent)
        try values.encode(notifications, forKey: .notifications)
        try values.encode(dockBadge, forKey: .dockBadge)
        try values.encode(statusBarParts, forKey: .statusBarParts)
        try values.encode(defaultFlow, forKey: .defaultFlow)
        try values.encode(scratch, forKey: .scratch)
        try values.encode(worktreesFolder, forKey: .worktreesFolder)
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
        let askModelsByName = askModels.map { ($0.key.rawValue, $0.value) }
        try values.encode(Dictionary(uniqueKeysWithValues: askModelsByName), forKey: .askModels)
        var agentValues = encoder.container(keyedBy: AnyKey.self)
        for agent in AgentKind.agents {
            try agentValues.encodeIfPresent(agentPaths[agent], forKey: AnyKey(stringValue: Self.pathKey(of: agent)))
        }
    }
}

/// The keys of a settings file as ``Settings`` reads them.
private struct SettingsValues {
    let container: KeyedDecodingContainer<Settings.CodingKeys>

    func contains(_ key: Settings.CodingKeys) -> Bool {
        container.contains(key)
    }

    /// Replaces `value` with the decoded one when the key holds a value of the right type.
    func update<T: Decodable>(_ value: inout T, _ key: Settings.CodingKeys) {
        // A bad value keeps the default: one broken setting must not cost the others.
        if let decoded = try? container.decodeIfPresent(T.self, forKey: key) {
            value = decoded
        }
    }

    /// Replaces an optional `value`; an explicit `null` clears it.
    func update<T: Decodable>(_ value: inout T?, _ key: Settings.CodingKeys) {
        guard container.contains(key) else { return }
        if (try? container.decodeNil(forKey: key)) == true {
            value = nil
            return
        }
        if let decoded = try? container.decode(T.self, forKey: key) {
            value = decoded
        }
    }
}
