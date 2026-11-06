import CoreGraphics
import DrakkarCore
import DrakkarState
import Foundation
import Observation

/// A kind of connection in Add connection, by its segment.
package enum ConnectionAddMode: Int, Sendable, CaseIterable {
    case mcp, ssh, secret

    var title: String {
        switch self {
        case .mcp: "MCP server"
        case .ssh: "SSH"
        case .secret: "Secret"
        }
    }
}

/// Where an SSH key comes from in a form.
package enum ConnectionKeyChoice: Sendable, Hashable {
    /// A file in `~/.ssh`, by the path a connection keeps.
    case file(String)
    case pasted
}

/// What Add connection opens with: empty for the user; a screen of its states fills it in.
package struct ConnectionAddDraft: Sendable, Hashable {
    package var mode = ConnectionAddMode.mcp
    package var text = ""
    package var name = ""
    package var host = ""
    package var port = "22"
    package var user = ""
    package var key: ConnectionKeyChoice?
    package var keyText = ""
    package var value = ""

    package init(
        mode: ConnectionAddMode = .mcp,
        text: String = "",
        name: String = "",
        host: String = "",
        user: String = "",
        key: ConnectionKeyChoice? = nil,
        keyText: String = "",
        value: String = ""
    ) {
        self.mode = mode
        self.text = text
        self.name = name
        self.host = host
        self.user = user
        self.key = key
        self.keyText = keyText
        self.value = value
    }
}

/// The dialog of Settings › Connections that is up or about to be.
package enum ConnectionsDialog: Sendable, Hashable {
    case add(ConnectionAddDraft)
    /// Set secret or Change secret of a connection's `${NAME}`.
    case secret(connection: String, name: String, isSet: Bool)
    /// Change key of an SSH connection.
    case key(connection: String)
    /// The question about the host of an SSH connection.
    case trust(connection: String)
    /// Delete of a connection automations use.
    case delete(connection: String, used: [String])
    /// Import, with what the agent's settings offer or why they can't be read.
    case importing(ConnectionImport, problem: ConnectionConfigError?)
}

/// The menu of a row, at the pointer.
struct ConnectionContextMenu: Equatable {
    /// The row it is the menu of.
    enum Target: Equatable {
        case connection(String)
        case folder(String)
    }

    var target: Target
    var point: CGPoint
}

/// The name of a folder, typed in its row of the list.
package struct ConnectionFolderNaming: Equatable, Identifiable {
    package let id = UUID()
    /// The folder renamed, `nil` for a new one.
    package var folder: String?
    /// The connection a new folder takes, as New Folder… of a row's menu does.
    package var moving: String?
    /// The name as typed.
    package var name: String
    /// Why the name given last can't be taken; it goes as the name changes.
    package var problem: String?

    package init(folder: String? = nil, moving: String? = nil, name: String = "", problem: String? = nil) {
        self.folder = folder
        self.moving = moving
        self.name = name
        self.problem = problem
    }
}

/// Where a connection dragged over the list would go.
enum ConnectionDropTarget: Equatable {
    /// Out of folders.
    case topLevel
    case folder(String)
}

/// What Settings › Connections shows besides the connections themselves.
@Observable
package final class ConnectionsPageState {
    /// The connection whose panel shows.
    package private(set) var selected: String?
    /// Asks the name field of this connection for the keyboard.
    package var renameRequest: String?
    /// The name typed that can't be taken and why, shown under the name field.
    package var renameProblem: ConnectionRenameProblem?
    /// JSON typed in a panel that doesn't parse, by connection: it stays in the editor, the last valid config works.
    package private(set) var configDrafts: [String: String] = [:]
    /// Why that JSON doesn't parse, by connection.
    package private(set) var configProblems: [String: ConnectionConfigError] = [:]
    /// Why the last change of a connection failed, by connection.
    package var changeProblems: [String: String] = [:]
    /// The secrets known to have a value, by connection; absent until asked.
    private(set) var values: [String: Set<String>] = [:]
    /// The dialog that is up or about to be.
    package var dialog: ConnectionsDialog?
    /// The row whose menu is open.
    var contextMenu: ConnectionContextMenu?
    /// The name of a folder being typed in the list.
    package var folderNaming: ConnectionFolderNaming?
    /// The folders whose connections are hidden, by name; the page forgets them when it goes.
    package var collapsedFolders: Set<String> = []
    /// Where a drag over the list is, by the drop zone that says so: one zone may say it is left after the next one
    /// says it is entered.
    private var dropsOver: [String: ConnectionDropTarget] = [:]
    /// False for a screen that sets the statuses itself: the page then asks no server about the row it shows.
    package var checksShownRow = true

    package init() {}

    /// Shows the panel of `name`.
    package func select(_ name: String?) {
        guard name != selected else { return }
        selected = name
        renameProblem = nil
    }

    /// Shows or hides the connections of a folder.
    package func toggle(folder name: String) {
        if collapsedFolders.remove(name) == nil { collapsedFolders.insert(name) }
    }

    /// Takes what was typed in a folder's name field; the reason it was refused goes.
    func typeFolderName(_ name: String) {
        guard folderNaming?.name != name else { return }
        folderNaming?.name = name
        folderNaming?.problem = nil
    }

    /// Where a connection dragged over the list would go: a folder lies inside the list, so it wins over it.
    var dropTarget: ConnectionDropTarget? {
        let targets = dropsOver.values
        return targets.first { $0 != .topLevel } ?? (targets.contains(.topLevel) ? .topLevel : nil)
    }

    /// Notes a drag coming over or leaving the drop zone `key`, which takes it to `target`.
    func noteDrop(over target: ConnectionDropTarget, key: String, isOver: Bool) {
        dropsOver[key] = isOver ? target : nil
    }

    /// Forgets every drop zone the drag was over, as it ends.
    func endDrop() {
        dropsOver = [:]
    }

    /// Keeps JSON that doesn't parse in the panel's editor, with why.
    package func keep(draft text: String, of name: String, problem: ConnectionConfigError) {
        configDrafts[name] = text
        configProblems[name] = problem
    }

    /// Forgets the JSON kept for a panel, as when it parsed or Esc put the config back.
    func dropDraft(of name: String) {
        configDrafts[name] = nil
        configProblems[name] = nil
    }

    /// Asks Keychain again which of `secrets` have a value.
    func refreshValues(of name: String, secrets: [String], store: ConnectionsStore) async {
        var known = Set<String>()
        for secret in secrets {
            // A Keychain that can't answer says nothing about the value, so the row keeps offering Change.
            let hasValue: Bool
            do throws(AutomationActionError) {
                hasValue = try await store.hasValue(secret, in: name)
            } catch {
                hasValue = true
            }
            if hasValue { known.insert(secret) }
        }
        values[name] = known
    }

    /// Notes that `secret` of `name` has a value now.
    func noteValue(_ secret: String, of name: String) {
        values[name, default: []].insert(secret)
    }
}

/// A name that could not be taken.
package struct ConnectionRenameProblem: Sendable, Hashable {
    package var connection: String
    /// What was typed, which stays in the field.
    package var typed: String
    package var text: String

    package init(connection: String, typed: String, text: String) {
        self.connection = connection
        self.typed = typed
        self.text = text
    }
}
