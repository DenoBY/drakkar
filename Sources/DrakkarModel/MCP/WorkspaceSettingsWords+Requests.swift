extension WorkspaceSettingsWords {
    package static func commands(of settings: ProjectWorkspaceSettings, preferences: ProjectPreferences) -> String {
        let text = Commands(settings: settings, preferences: preferences).text
        guard let asked = settings.asked else { return text }
        let change = "a change of \(names(asked.changed)) waits for the user's Allow in Workspace settings"
        return "\(text). Not applied yet: \(change), see waiting_for_allow.request"
    }

    package static func askedNote(_ asked: AskedWorkspaceCommands) -> String {
        let changed = asked.changed
        return "The commands are not changed yet: \(names(changed)) \(changed.count == 1 ? "waits" : "wait") for the "
            + "user's Allow. \(untilAllow(asked)) Tell the user to click Allow in Workspace settings."
    }

    package static func request(_ asked: AskedWorkspaceCommands) -> JSONValue {
        let author = asked.request.author
        var object: [String: JSONValue] = [
            "by": .string(
                author.place.isEmpty ? author.agent.displayName : "\(author.agent.displayName) in \(author.place)"
            ),
            "note": .string(untilAllow(asked)),
        ]
        for command in asked.changed { object[toolName(of: command)] = .string(asked.commands.text(of: command) ?? "") }
        return .object(object)
    }

    /// The refusal of a run of a project's setup or full setup, `nil` when it may run.
    ///
    /// While a new text an agent asked for waits, the setup that works is the one before it: a run would pass or fail
    /// for a command the agent did not save.
    package static func notRun(_ settings: ProjectWorkspaceSettings, preferences: ProjectPreferences) -> String? {
        if let asked = settings.asked, asked.hasNewText { return "Not run: \(oldWouldRun(asked))" }
        let commands = Commands(settings: settings, preferences: preferences)
        return commands.runsWithoutAsking ? nil : notRun(commands)
    }

    package static func notTried(
        _ project: String,
        _ settings: ProjectWorkspaceSettings,
        preferences: ProjectPreferences
    ) -> String? {
        if let asked = settings.asked, asked.hasNewText {
            return "Not tried: \(oldWouldRun(asked, of: project))"
        }
        let commands = Commands(settings: settings, preferences: preferences)
        return commands.runsWithoutAsking ? nil : notTried(project, commands)
    }

    private static func oldWouldRun(_ asked: AskedWorkspaceCommands, of project: String? = nil) -> String {
        let saved = "the \(names(asked.changed)) you, the agent, saved" + (project.map { " for \($0)" } ?? "")
        let waits = "\(asked.changed.count == 1 ? "waits" : "wait") for the user's Allow in Workspace settings"
        let reason = asked.verb == .add ? "nothing runs until then" : "until then this would run the old commands"
        return "\(saved) \(waits); \(reason). Tell the user."
    }

    private static func untilAllow(_ asked: AskedWorkspaceCommands) -> String {
        let old = asked.changed.subtracting(asked.added)
        let sentences = [
            old.isEmpty ? nil : "Until then \(names(old)) \(old.count == 1 ? "works" : "work") as before.",
            asked.added.isEmpty
                ? nil : "The new \(names(asked.added)) \(asked.added.count == 1 ? "does" : "do") not run until then.",
        ]
        return sentences.compactMap(\.self).joined(separator: " ")
    }

    private static func names(_ commands: Set<PendingWorkspaceCommands.Command>) -> String {
        let order: [PendingWorkspaceCommands.Command] = [.setup, .fullSetup, .teardown]
        let names = order.filter(commands.contains).map {
            $0.pick(setup: "setup", teardown: "teardown", fullSetup: "full setup")
        }
        guard let last = names.last, names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + last
    }
}
