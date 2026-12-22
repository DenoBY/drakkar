import AppKit
import DrakkarModel
import DrakkarState

/// The parts of the app the project window works with, handed to its ``WindowHooks`` all at once.
///
/// The composition root names each one, with no default to fall back on: a part it forgot would do nothing, silently.
@MainActor
package struct WindowParts {
    /// Review, which performs the ``ReviewAction``s.
    package var review: (any ReviewPerformer)?
    /// The Git screens, which perform the ``GitAction``s.
    package var git: (any GitPerformer)?
    /// The Sessions mode (⌘2).
    package var sessions: (any WorkAreaProvider)?
    /// The Files panel (⇧⌘E) and the file tabs of the Workspaces mode: the tree, the editor and its status bar; it
    /// performs the ``FilesAction``s.
    package var files: (any FilesPerformer)?
    /// The Review mode (View › Review).
    package var reviewMode: (any WorkAreaProvider)?
    /// The Backlog mode (⌘3).
    package var backlog: (any WorkAreaProvider)?
    /// Views of custom tabs by ``CustomTabContent/kind``, for a part of the app that draws a tab of its own.
    package var tabContent: [String: (ProjectStore, TabModel) -> NSView]
    /// The coordinator of the windows, which performs the ``WindowAction``s; weak, as it holds the hooks.
    package weak var windows: (any WindowPerformer)?
    /// The app, which performs the ``AppAction``s; weak, as it holds the hooks.
    package weak var app: (any AppPerformer)?
    /// What lives on which machine, for the labels, machine filters and link states of the window; `nil` shows
    /// nothing of servers.
    package var machines: MachineMarks?
    /// The sheets of a project's machines: Add to, Remove from, Open folder on a server, Move to; `nil` hides
    /// their menu items.
    package var machineSheets: MachineSheets?
    /// The machines' problems in the bell and what happened without this Mac; `nil` shows none.
    package var machineBell: MachineBell?
    /// The places of projects, for the Machine row of New workspace; weak, as the connection to servers holds them.
    /// `nil` keeps this Mac alone.
    package weak var places: (any ProjectPlaces)?

    package init(
        review: (any ReviewPerformer)?,
        git: (any GitPerformer)?,
        sessions: (any WorkAreaProvider)?,
        files: (any FilesPerformer)?,
        reviewMode: (any WorkAreaProvider)?,
        backlog: (any WorkAreaProvider)?,
        tabContent: [String: (ProjectStore, TabModel) -> NSView],
        windows: (any WindowPerformer)?,
        app: (any AppPerformer)?,
        machines: MachineMarks?,
        machineSheets: MachineSheets?,
        machineBell: MachineBell?,
        places: (any ProjectPlaces)?
    ) {
        self.review = review
        self.git = git
        self.sessions = sessions
        self.files = files
        self.reviewMode = reviewMode
        self.backlog = backlog
        self.tabContent = tabContent
        self.windows = windows
        self.app = app
        self.machines = machines
        self.machineSheets = machineSheets
        self.machineBell = machineBell
        self.places = places
    }

    /// No part: what a harness or a test starts from, to name only the parts it has.
    package static var none: WindowParts {
        WindowParts(
            review: nil,
            git: nil,
            sessions: nil,
            files: nil,
            reviewMode: nil,
            backlog: nil,
            tabContent: [:],
            windows: nil,
            app: nil,
            machines: nil,
            machineSheets: nil,
            machineBell: nil,
            places: nil
        )
    }
}
