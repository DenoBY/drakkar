import DrakkarCore
import DrakkarModel

enum SettingsHeading: String, CaseIterable {
    case startup = "STARTUP"
    case closing = "CLOSING"
    case sleep = "SLEEP"
    case updates = "UPDATES"
    case theme = "THEME"
    case fonts = "FONTS"
    case programs = "PROGRAMS"
    case permissionMode = "PERMISSION MODE"
    case statusBar = "STATUS BAR"
    case sidebar = "SIDEBAR"
    case workspaces = "WORKSPACES"
    case agentWorkspaces = "AGENT WORKSPACES"
    case git = "GIT"
    case review = "REVIEW"
    case everyProject = "IN EVERY PROJECT"
    case oneProject = "IN ONE PROJECT"
}

/// The choices and actions of the settings rows: a page draws them and the search finds its row by them.
enum SettingsWords {
    static let onStart = [
        SettingsSegment(id: Settings.StartBehavior.reopen.rawValue, label: "Reopen projects and tabs"),
        SettingsSegment(id: Settings.StartBehavior.welcome.rawValue, label: "Show Welcome"),
    ]
    static let cursor = [
        SettingsSegment(id: Settings.CursorStyle.bar.rawValue, label: "Bar"),
        SettingsSegment(id: Settings.CursorStyle.block.rawValue, label: "Block"),
        SettingsSegment(id: Settings.CursorStyle.underline.rawValue, label: "Underline"),
    ]
    static let optionKey = [
        SettingsSegment(id: Settings.OptionKey.symbols.rawValue, label: "Types symbols"),
        SettingsSegment(id: Settings.OptionKey.leftMeta.rawValue, label: "Left ⌥ is Meta"),
        SettingsSegment(id: Settings.OptionKey.bothMeta.rawValue, label: "Both are Meta"),
    ]
    static let reviewOpenMode = [
        SettingsSegment(id: Settings.ReviewOpenMode.diff.rawValue, label: "Diff"),
        SettingsSegment(id: Settings.ReviewOpenMode.final.rawValue, label: "Final code"),
    ]
    static let themes = [SettingsOption(id: "darcula", label: "Darcula", note: "dark")]
    static let loginShell = "Login shell"
    static let scrollbackUnit = "lines per pane"
    static let unsafeMode = "unsafe"

    static let checkNow = "Check now"
    static let onBattery = "On battery too"
    static let choose = "Choose…"
    static let reset = "Reset"
    static let change = "Change…"
    static let useDefault = "Use default"
    static let checkAgain = "Check again"
    static let installInTerminal = "Install in terminal"

    static let inWindow = "In window"
    static let macOS = "macOS"
    static let sound = "Sound"
    static let chooseFile = "Choose file…"

    static let removeMachine = "Remove machine…"
    static let syncConnections = "Sync connections"
    static let syncInstructions = "Sync my agents' instructions"

    static func fetch(everyMinutes minutes: Int) -> String {
        "Fetch from remotes every \(minutes) minutes"
    }
}
