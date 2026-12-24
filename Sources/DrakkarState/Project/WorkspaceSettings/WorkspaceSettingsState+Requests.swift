import DrakkarModel
import DrakkarServices
import Foundation

extension WorkspaceSettingsState {
    /// Keeps `change` for the user's answer in place of the request before it, `nil` for nothing asked any more.
    ///
    /// Questions "Run this setup?" about what it asked before close, and their workspaces ask anew.
    func ask(_ change: WorkspaceCommandsChange?, by author: AgentChangeAuthor) {
        updatePreferences { entry in
            entry.commandsRequest = change.map { WorkspaceCommandsRequest(by: author, $0) }
            entry.workspaceSetupAnswered = true
        }
        revision += 1
        delegate?.settleSetupQuestionsSoon()
    }

    @discardableResult
    package func answerAllow(_ shown: AskedWorkspaceCommands) async -> Bool {
        do {
            try await allow(shown)
            return true
        } catch {
            delegate?.notice = .failure(title: "Not allowed", detail: Self.fileMessage(of: error))
            // The card shows what the refused Allow did not make.
            revision += 1
            return false
        }
    }

    package func answerDecline(_ shown: AskedWorkspaceCommands) {
        do {
            try decline(shown.request.id)
        } catch {
            delegate?.notice = .failure(title: "Not declined", detail: ErrorText.of(error))
            revision += 1
        }
    }

    /// Makes the request `shown`, only while it, the commands that work and the scripts of `.drakkar/workspace/` are
    /// as the user saw them.
    ///
    /// The set it leaves is approved as well, unless it holds what the box does not show: a script changed since the
    /// user last approved commands, or a command they neither allowed nor typed. "Run this setup?" then asks about it.
    ///
    /// - Throws: ``AgentRequestGone``, or the error of writing `workspace.json`.
    func allow(_ shown: AskedWorkspaceCommands) async throws {
        // What is allowed is compared with the files as they are now, not as last read.
        _ = try await readFiles()
        let settings = snapshot()
        guard settings.asked == shown else { throw AgentRequestGone() }
        try await make(shown, approving: approves(shown, in: settings) ? shown.commands : nil)
        await delegate?.settleSetupQuestions()
    }

    func decline(_ id: UUID) throws {
        guard preferences.commandsRequest?.id == id else { throw AgentRequestGone() }
        updatePreferences { $0.commandsRequest = nil }
        revision += 1
        delegate?.settleSetupQuestionsSoon()
    }

    /// Run in "Run this setup?": approves the commands the question showed.
    ///
    /// They must still be what would run, or what an agent asks to add: for the latter Run is the Allow of all the new
    /// texts of its request, which the question shows, while a command the request takes away keeps waiting. A text
    /// replaced since is not approved: an agent asking for it again would then pass without Allow. Scripts changed
    /// since are no reason to refuse: the next question names what changed.
    func approve(_ commands: WorkspaceCommands) async {
        let settings = snapshot()
        if settings.approvable?.hasTexts(of: commands) == true {
            updatePreferences { $0.approve(commands) }
        } else if let asked = settings.asked?.withoutRemovals, !asked.added.isEmpty,
            asked.commands.hasTexts(of: commands)
        {
            do {
                try await make(asked, approving: commands)
            } catch {
                delegate?.notice = .failure(title: "Not allowed", detail: Self.fileMessage(of: error))
                revision += 1
            }
        }
    }

    private func make(_ asked: AskedWorkspaceCommands, approving approved: WorkspaceCommands?) async throws {
        let inFile = snapshot().source == .repoFile
        if inFile { try await write(asked) }
        updatePreferences { entry in
            if !inFile {
                for command in asked.changed { entry[keyPath: Self.own(command)] = asked.commands.text(of: command) }
                let anyLeft = PendingWorkspaceCommands.Command.allCases.contains {
                    entry[keyPath: Self.own($0)] != nil
                }
                // With the last command gone nothing is left to check against the scripts.
                entry.commandsCheckScripts = asked.hasNewText || (entry.commandsCheckScripts && anyLeft)
            }
            entry.pendingCommands = entry.pendingCommands?.without(asked.changed)
            // Re-read after await: the agent may have asked for something else meanwhile, which keeps waiting.
            if let waiting = entry.commandsRequest, waiting.id == asked.request.id {
                entry.commandsRequest = waiting.change.without(Set(asked.request.change.edits.keys)).map {
                    WorkspaceCommandsRequest(by: waiting.author, $0)
                }
            }
            if let approved { entry.approve(approved) }
        }
        revision += 1
        delegate?.promoteSharedDatabaseStrips()
    }

    private func write(_ asked: AskedWorkspaceCommands) async throws {
        guard let bytes = try await readFiles().configToChange(),
            try WorkspaceConfig.decode(bytes).commands.hasTexts(of: asked.working)
        else { throw AgentRequestGone() }
        let edits = asked.request.change.edits.filter { asked.changed.contains($0.key) }
        do {
            try await writeConfig(
                .replace(
                    WorkspaceConfigEdit(
                        setup: edits[.setup] ?? .unchanged,
                        teardown: edits[.teardown] ?? .unchanged,
                        fullSetup: edits[.fullSetup] ?? .unchanged
                    ),
                    expecting: bytes
                )
            )
        } catch WorkspaceFilesError.changedMeanwhile {
            throw AgentRequestGone()
        }
    }

    private func approves(_ asked: AskedWorkspaceCommands, in settings: WorkspaceSettingsSnapshot) -> Bool {
        guard asked.hasNewText else { return settings.approvable != nil && settings.isApproved }
        return changedFiles(of: asked.commands).isEmpty
            && !hasCommandUnseen(in: asked.commands, besides: asked.changed)
    }

    /// True when a command of `commands` the box does not show, one not in `shown`, is not one the user saw as such:
    /// not approved in any set and not their own text on this Mac.
    func hasCommandUnseen(in commands: WorkspaceCommands, besides shown: Set<PendingWorkspaceCommands.Command>)
        -> Bool
    {
        let kept = preferences
        return PendingWorkspaceCommands.Command.allCases.contains { command in
            guard !shown.contains(command),
                let text = WorkspaceConfig.normalizedCommand(commands.text(of: command))
            else { return false }
            let isOwn = WorkspaceConfig.normalizedCommand(kept[keyPath: Self.own(command)]) == text
            let wasApproved = kept.approvedCommands.contains {
                WorkspaceConfig.normalizedCommand($0.text(of: command)) == text
            }
            return !isOwn && !wasApproved
        }
    }
}

extension ProjectPreferences {
    mutating func approve(_ commands: WorkspaceCommands) {
        skippedCommands.removeAll { $0 == commands }
        if !approvedCommands.contains(commands) { approvedCommands.append(commands) }
    }
}
