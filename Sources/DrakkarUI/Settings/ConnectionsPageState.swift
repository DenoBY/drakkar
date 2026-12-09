import CoreGraphics
import DrakkarCore
import DrakkarModel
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
    /// The folder the new connection goes to, `nil` for the top level.
    package var folder: String?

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
    /// Key on <machine>: the path of an SSH connection's key on a server.
    case machineKey(connection: String, machine: String)
    /// The question about the host of an SSH connection.
    case trust(connection: String)
    /// Delete of a connection automations use.
    case delete(connection: String, used: [String])
    /// Import, with what the agent's settings offer or why they can't be read.
    case importing(ConnectionImport, problem: ConnectionConfigError?)
    /// The question before a folder or a connection is bound anew while automations of other projects use it.
    case bind(ConnectionBindQuestion)
    /// The question before a connection moves into a folder bound to a project while automations of others use it.
    case moveIntoBound(ConnectionBoundMoveQuestion)
}

/// A move into a folder bound to a project that stops automations of others, waiting for the user's yes.
package struct ConnectionBoundMoveQuestion: Sendable, Hashable {
    package var move: ConnectionMove
    /// The automations that stop, with the names of their projects.
    package var users: [ConnectionBindQuestion.User]

    package init(move: ConnectionMove, users: [ConnectionBindQuestion.User]) {
        self.move = move
        self.users = users
    }
}

/// A binding of a folder or a connection that stops automations of other projects, waiting for the user's yes.
package struct ConnectionBindQuestion: Sendable, Hashable {
    /// An automation that stops, with the name of its project, `No project` for none.
    package struct User: Sendable, Hashable {
        package var name: String
        package var project: String

        package init(name: String, project: String) {
            self.name = name
            self.project = project
        }
    }

    package var target: ConnectionBindingChange.Target
    package var binding: ConnectionBinding
    /// The names of its projects and of Scratch, as the page lists them.
    package var names: [String]
    /// How many connections it takes: a folder's, or one.
    package var count: Int
    package var users: [User]

    package init(
        target: ConnectionBindingChange.Target,
        binding: ConnectionBinding,
        names: [String],
        count: Int,
        users: [User]
    ) {
        self.target = target
        self.binding = binding
        self.names = names
        self.count = count
        self.users = users
    }
}

/// A move of a connection to another folder, waiting for the user's yes when it stops automations.
package struct ConnectionMove: Sendable, Hashable {
    /// The connection's full name.
    package var connection: String
    /// The folder it goes to, `nil` for the top level.
    package var folder: String?
    /// Where a drop puts it; `nil` for the end of the folder, or under its folder.
    package var place: ConnectionListPlace?
    /// True when New Folder… makes the folder it goes to.
    package var makesFolder = false
    /// The automations of other projects the user already let it stop, going into a folder bound to a project.
    package var stopping: [String] = []

    package init(
        connection: String,
        folder: String?,
        place: ConnectionListPlace? = nil,
        makesFolder: Bool = false
    ) {
        self.connection = connection
        self.folder = folder
        self.place = place
        self.makesFolder = makesFolder
    }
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

/// What Settings › Connections shows besides the connections themselves.
@Observable
package final class ConnectionsPageState {
    /// The connection whose panel shows.
    package private(set) var selected: String?
    /// The folder whose panel shows instead, picked by its header.
    package private(set) var selectedFolder: String?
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
    /// The row or folder being dragged in the list, and where a drop would put it.
    var drag: ConnectionDrag?
    /// Where the rows of the list lie in the page, by row id, for the drag to find its gaps.
    @ObservationIgnored var rowFrames: [String: CGRect] = [:]
    /// Where the list lies in the page.
    @ObservationIgnored var listFrame: CGRect = .zero
    /// True from an Esc during a drag until the button goes up: the drag stays cancelled until then.
    @ObservationIgnored var isDragCancelled = false
    @ObservationIgnored let dragEscape = ConnectionDragEscape()

    package init() {}

    /// Shows the panel of `name`.
    package func select(_ name: String?) {
        guard name != selected || selectedFolder != nil else { return }
        selected = name
        selectedFolder = nil
        renameProblem = nil
    }

    /// Shows the panel of the folder `name`.
    package func selectFolder(_ name: String?) {
        guard name != selectedFolder else { return }
        selectedFolder = name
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

    /// Forgets a drag as the button goes up or the page goes: the next press starts afresh.
    func endDrag() {
        drag = nil
        isDragCancelled = false
        dragEscape.stop()
    }

    /// Stops a drag where it is, as Esc does: nothing moves, and the rest of the drag does nothing.
    func cancelDrag() {
        drag = nil
        isDragCancelled = true
        dragEscape.stop()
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

    /// Makes what the page keeps of connections follow their new names; the panel shown goes with its connection.
    func follow(_ renames: [ConnectionRename]) {
        for rename in renames {
            if selected == rename.from { selected = rename.to }
            if renameRequest == rename.from { renameRequest = rename.to }
            if renameProblem?.connection == rename.from { renameProblem = nil }
            changeProblems[rename.to] = changeProblems.removeValue(forKey: rename.from)
            configDrafts[rename.to] = configDrafts.removeValue(forKey: rename.from)
            configProblems[rename.to] = configProblems.removeValue(forKey: rename.from)
            // A plain secret's value goes by its name in its folder, which the rename changed too.
            values[rename.to] = values.removeValue(forKey: rename.from).map { known in
                let old = ConnectionName.short(of: rename.from)
                guard known.contains(old) else { return known }
                return known.subtracting([old]).union([ConnectionName.short(of: rename.to)])
            }
        }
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
