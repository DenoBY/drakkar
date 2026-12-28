import DrakkarModel
import DrakkarProtocol

package struct MacEngineParts: Sendable {
    package var languageServers: LanguageServerSetup
    package var connections: any ConnectionsBook & ConnectionsBookEdits
    package var automations: AutomationRunnerParts
    package var ask: AskParts
    package var flowPlugins: FlowPluginSetup
    package var flowFold: @Sendable (String) -> String
    package var devices: DeviceParts

    package init(
        languageServers: LanguageServerSetup,
        connections: any ConnectionsBook & ConnectionsBookEdits,
        automations: AutomationRunnerParts,
        ask: AskParts,
        flowPlugins: FlowPluginSetup,
        flowFold: @escaping @Sendable (String) -> String,
        devices: DeviceParts
    ) {
        self.languageServers = languageServers
        self.connections = connections
        self.automations = automations
        self.ask = ask
        self.flowPlugins = flowPlugins
        self.flowFold = flowFold
        self.devices = devices
    }
}

package struct ServerEngineParts: Sendable {
    package var gitAccess: GitAccess
    package var languageServers: LanguageServerSetup
    package var connections: ConnectionStore
    package var automations: ServerFolderPart<AutomationRunnerParts>
    package var ask: AskParts
    package var daemon: any HostDaemonControl
    package var flowPlugins: ServerFolderPart<FlowPluginSetup>
    package var devices: ServerFolderPart<DeviceParts>
    package var configuration: FrameConnection.Configuration
    package var retireWait: Duration

    package init(
        gitAccess: GitAccess,
        languageServers: LanguageServerSetup,
        connections: ConnectionStore,
        automations: ServerFolderPart<AutomationRunnerParts>,
        ask: AskParts,
        daemon: any HostDaemonControl,
        flowPlugins: ServerFolderPart<FlowPluginSetup>,
        devices: ServerFolderPart<DeviceParts>,
        configuration: FrameConnection.Configuration,
        retireWait: Duration
    ) {
        self.gitAccess = gitAccess
        self.languageServers = languageServers
        self.connections = connections
        self.automations = automations
        self.ask = ask
        self.daemon = daemon
        self.flowPlugins = flowPlugins
        self.devices = devices
        self.configuration = configuration
        self.retireWait = retireWait
    }
}

/// A part of a server that lives in a folder of its machine: every server has it, unless its disk refuses the folder,
/// which the daemon logs and serves without it.
package enum ServerFolderPart<Part: Sendable>: Sendable {
    case kept(Part)
    case folderRefused

    package var part: Part? {
        if case .kept(let part) = self { part } else { nil }
    }
}

enum MachineConnections: Sendable {
    case own(any ConnectionsBook & ConnectionsBookEdits)
    case copy(any ConnectionsBook)
    case none

    var book: (any ConnectionsBook)? {
        switch self {
        case .own(let book): book
        case .copy(let book): book
        case .none: nil
        }
    }

    var edits: (any ConnectionsBookEdits)? {
        if case .own(let book) = self { book } else { nil }
    }
}

enum MachineAutomations: Sendable {
    case served(AutomationRunnerParts)
    case folderRefused
    case none

    var parts: AutomationRunnerParts? {
        if case .served(let parts) = self { parts } else { nil }
    }

    var areServed: Bool {
        switch self {
        case .served: true
        case .folderRefused, .none: false
        }
    }
}
