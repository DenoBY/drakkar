/// The machine whose automations an agent's tools reach, as their words name it.
package enum AutomationToolMachine: Sendable, Hashable {
    /// This Mac: its window answers its agents.
    case mac
    /// A server: its engine answers its agents.
    case server

    /// Where what the agent saves is written: `this Mac`, `this server`.
    package var name: String {
        switch self {
        case .mac: "this Mac"
        case .server: "this server"
        }
    }

    /// Why a firing was missed, as `missed_within_hours` counts from it.
    package var missedFiring: String {
        switch self {
        case .mac: "the Mac slept through it"
        case .server: "the server was off through it"
        }
    }

    /// The same, for the schema's word on `missed_within_hours`.
    package var asleep: String {
        switch self {
        case .mac: "the Mac was asleep"
        case .server: "the server was off"
        }
    }
}

/// How Drakkar wants automations written: the guide the `automation_guide` tool gives an agent before it saves
/// one.
package enum AutomationGuide {
    /// Returns the guide, by section: what an automation is, the prompt, the report, the schedule, tasks at once,
    /// Allow, reading runs.
    ///
    /// - Parameters:
    ///   - inScratch: Whether the caller is the agent of Scratch, which names an automation's project.
    ///   - machine: The machine whose automations the agent reaches.
    /// - Returns: The guide.
    package static func guide(inScratch: Bool, on machine: AutomationToolMachine = .mac) -> String {
        let save = AutomationMCPTools.automationSave
        let result = AutomationMCPTools.automationResult
        let runs = AutomationMCPTools.automationRuns
        let range = Automation.tasksAtOnceRange
        let project =
            inScratch
            ? "- `project` names the project it works with, by its name on Drakkar's list or its folder; without it "
                + "an automation has no project.\n"
            : "- It belongs to the project you work in; other projects' automations are for Scratch.\n"
        return "Automations\n"
            + "- An automation is a prompt an agent runs on a schedule or by hand, leaving its result in the Inbox. "
            + "It is a folder with PROMPT.md, automation.json, skills/<name>/SKILL.md and any scripts; \(save) "
            + "writes them with `files`, never automation.json itself.\n"
            + "- \(save) without `automation` creates one; with it, fields you leave out stay as they are and null "
            + "clears an optional one.\n"
            + project
            + "- `agent` is who runs it, each with models and tools of its own: a model or a tool of one is not the "
            + "other's. Commands of an agent that has the tool network reach the network only with it turned on.\n"
            + "\nThe prompt\n"
            + "- Say what to look at, what counts as a problem and what to leave alone; put long how-tos in a skill "
            + "of the folder and name it in the prompt.\n"
            + "- Don't set a format for problems inside `body`: a run reports through inbox_report, and `body` is "
            + "only the overall conclusion.\n"
            + "\nThe report\n"
            + "- inbox_report takes `title`, `body` and `tasks`: each problem found and each thing to do is an "
            + "item of `tasks` of its own, which the user reads, starts in an agent or sends to the backlog one by "
            + "one.\n"
            + "- A problem is an item with any of `group`, `severity`, `tag`, `summary` or `solution`; it shows "
            + "as a card. An item with only `title` and `detail` is a plain task.\n"
            + "- `severity`: `urgent` for harm going on right now, `high` for what should be done soon, `normal`, "
            + "the default, for the rest. In a group urgent comes first, then high, then normal.\n"
            + "- `group` lists problems under a name, such as a service or an area, in the order the groups first "
            + "appear; `tag` is a short label of what it concerns, such as `code` or `server`.\n"
            + "- `summary` is what is wrong in 1 or 2 sentences and `solution` what to do in one, both inline "
            + "Markdown. Always fill in `detail`: an agent started on an item gets only `title` and `detail`.\n"
            + "- Write `body` and `detail` with real line breaks, not `\\n` escapes.\n"
            + "- In a project of several repositories `repositories` names the ones an item touches.\n"
            + "- `kind`: `digest` for a result only to read. inbox_ask asks the user a question the run can't go "
            + "on without.\n"
            + "\nThe schedule\n"
            + "- `when` is manual by default; the user ticks an automation to put it on its schedule. "
            + "`missed_within_hours` is how long after a firing \(machine.missedFiring) it may still run.\n"
            + "\nTasks at once\n"
            + "- With drakkar.start_task in its tools, a run starts tasks in workspaces of their own. "
            + "`tasks_at_once` is how many of one automation's tasks run at once, \(range.lowerBound) to "
            + "\(range.upperBound), \(Automation.defaultTasksAtOnce) by default; the others wait in the Inbox "
            + "in order.\n"
            + "\nAllow\n"
            + "- What you save is kept on \(machine.name), not in your branch or the repository, and waits until the "
            + "user clicks Allow in Settings › Automations: a new automation does not run, and one you change goes on "
            + "as it was; that goes for `tasks_at_once` too. A second change before that adds to the first.\n"
            + "- You, the agent, can't allow it: name where to allow it and stop. Call automation_run when the "
            + "user comes back to you: it refuses a new automation that waits, and runs one whose change waits as it "
            + "was.\n"
            + "- Use \(save) and automation_run only when the user asks for an automation, a change to one or a "
            + "run.\n"
            + "\nReading runs\n"
            + "- automation_run starts a run and answers at once; its result goes to the Inbox the usual way.\n"
            + "- \(result) reads the last run, or the one `run` names, under `last_run` or `run`: status, "
            + "result, its `tasks` (with `tasks_cut` when they did not all fit), why it failed and the tools it "
            + "was refused.\n"
            + "- \(runs) lists past runs, newest first, each with its id and `task_count`."
    }
}
