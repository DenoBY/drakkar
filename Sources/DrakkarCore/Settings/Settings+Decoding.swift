import Foundation

extension Settings {
    enum CodingKeys: String, CodingKey {
        case onStart, askBeforeQuitWhileWorking, askBeforeClosingRunningPane, askBeforeClosingWorkingAgent
        case closingSwitchesSplit
        case checkForUpdates, keepAwakeWhileWorking
        case interfaceFontSize, interfaceFontSizeScalesWindow, terminalFont, terminalFontSize
        case shell, scrollbackLines, cursor, optionKey, copyOnSelect
        case claudePath, notifyWhenNeedsYou, notifyWhenFinished, dockBadge
        case claudeStatusLine, statusLineSegments, defaultFlow
        case worktreesFolder, branchPrefix, branchTypes, deleteBranchWhenMerged, fetchIntervalMinutes
        case agentsCanCreateWorkspaces
        case reviewOpenMode, autosave, shortcutsFollowKeyPosition
        case keymap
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
        var scalesWindow = false
        values.update(&scalesWindow, .interfaceFontSizeScalesWindow)
        // Older versions saved their default 13 like any choice: it follows the new default once.
        if !scalesWindow, interfaceFontSize == Self.oldDefaultInterfaceFontSize {
            interfaceFontSize = Self().interfaceFontSize
        }
        values.update(&terminalFont, .terminalFont)
        values.update(&terminalFontSize, .terminalFontSize)
        values.update(&shell, .shell)
        values.update(&scrollbackLines, .scrollbackLines)
        values.update(&cursor, .cursor)
        values.update(&optionKey, .optionKey)
        values.update(&copyOnSelect, .copyOnSelect)
        values.update(&claudePath, .claudePath)
        values.update(&notifyWhenNeedsYou, .notifyWhenNeedsYou)
        values.update(&notifyWhenFinished, .notifyWhenFinished)
        values.update(&dockBadge, .dockBadge)
        values.update(&claudeStatusLine, .claudeStatusLine)
        values.update(&statusLineSegments, .statusLineSegments)
        values.update(&defaultFlow, .defaultFlow)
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
        values.update(&shortcutsFollowKeyPosition, .shortcutsFollowKeyPosition)
        values.update(&keymap, .keymap)
    }
}

extension Settings {
    /// The Interface font size older versions started with and saved.
    static let oldDefaultInterfaceFontSize: Double = 13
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
