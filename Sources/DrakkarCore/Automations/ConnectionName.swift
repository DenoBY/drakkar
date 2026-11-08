import DrakkarModel
import Foundation

/// A connection's full name: `<folder>.<name>` inside a folder, `<name>` at the top level.
///
/// The full name is the connection's identity: its tools' prefix, as in `primrose.landing.exec`, its Keychain items and
/// whatever else goes by its name. Neither part holds a dot, so the first one splits it.
package enum ConnectionName {
    /// What joins a folder and a name.
    package static let separator: Character = "."
    /// Drakkar's own server's name, which no connection outside folders and no folder may take.
    package static let reserved = MCPProtocol.serverName

    /// Returns the full name of `name` in `folder`, `nil` for the top level.
    package static func full(_ name: String, in folder: String?) -> String {
        folder.map { "\($0)\(separator)\(name)" } ?? name
    }

    /// The folder of the full name `name`, `nil` for one at the top level.
    package static func folder(of name: String) -> String? {
        name.firstIndex(of: separator).map { String(name[..<$0]) }
    }

    /// The name within its folder: `landing` of `primrose.landing`.
    package static func short(of name: String) -> String {
        name.firstIndex(of: separator).map { String(name[name.index(after: $0)...]) } ?? name
    }

    /// How the folder and the name read together on the page: `primrose/API_KEY`.
    package static func shown(_ name: String) -> String {
        folder(of: name).map { "\($0)/\(short(of: name))" } ?? name
    }

    /// The name with its dot as `_`: how agents whose tools' names hold only letters, digits, `_` and `-` spell it.
    package static func flat(_ name: String) -> String {
        name.replacing(String(separator), with: "_")
    }

    /// The env name a plain secret reaches scripts under: in a folder, the folder in capitals with `-` as `_` first.
    ///
    /// `primrose.API_KEY` is `PRIMROSE_API_KEY`, `drakkar-site.API_KEY` is `DRAKKAR_SITE_API_KEY`.
    package static func envName(of name: String) -> String {
        guard let folder = folder(of: name) else { return name }
        return "\(folder.uppercased().replacing("-", with: "_"))_\(short(of: name))"
    }

    /// Returns the folder's name as it is kept: what was typed made kebab-case, `nil` for one that is blank.
    package static func folderName(from typed: String) -> String? {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return FlowSlug.make(from: trimmed, fallback: "folder", reserved: [])
    }

    /// Whether `name` can be one part of a full name: letters, digits, `-` and `_`, not starting with `-`.
    package static func isValidPart(_ name: some StringProtocol) -> Bool {
        let scalars = name.unicodeScalars
        guard let first = scalars.first, first != "-" else { return false }
        return scalars.allSatisfy { scalar in
            ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) || ("0"..."9").contains(scalar)
                || scalar == "-" || scalar == "_"
        }
    }

    /// Whether `name` can be the full name of a connection of `kind`; a plain secret's name and env name must be env
    /// names.
    package static func isValid(_ name: String, kind: ConnectionKind) -> Bool {
        if let folder = folder(of: name), !isValidPart(folder) { return false }
        let short = short(of: name)
        if case .secret = kind {
            return SecretReference.isValidName(short) && SecretReference.isValidName(envName(of: name))
        }
        return isValidPart(short)
    }

    /// Returns why `name` can't be the full name of a connection of `kind`, `nil` when it can.
    ///
    /// Names are unique within their folder or the top level; one at the top level is neither a folder's nor
    /// Drakkar's own; agents tell no two apart only by the dot (``flat(_:)``); scripts get no two plain secrets under
    /// one env name.
    ///
    /// - Parameters:
    ///   - name: The full name.
    ///   - kind: What the connection is.
    ///   - others: Every other connection, the one renamed left out.
    ///   - folders: The folders there are.
    /// - Returns: The problem.
    package static func problem(
        naming name: String,
        kind: ConnectionKind,
        among others: [Connection],
        folders: [String]
    ) -> ConnectionNameProblem? {
        if others.contains(where: { $0.name == name }) {
            return folder(of: name).map { .folderHas(folder: $0, name: short(of: name)) } ?? .connectionExists(name)
        }
        if let folder = folder(of: name) {
            if isReserved(folder) { return .reserved(folder) }
            if let other = others.first(where: {
                $0.folder == nil && $0.name.caseInsensitiveCompare(folder) == .orderedSame
            }) {
                return .connectionExists(other.name)
            }
        } else {
            if isReserved(name) { return .reserved(name) }
            if folders.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                return .folderExists(name)
            }
        }
        if case .secret = kind {
            let env = envName(of: name)
            if let other = others.first(where: { $0.kind == .secret && envName(of: $0.name) == env }) {
                return .sameEnv(other: shown(other.name), env: env)
            }
        } else {
            let spelled = flat(name)
            if let other = others.first(where: { $0.kind != .secret && flat($0.name) == spelled }) {
                return .sameForAgents(other: other.name, as: spelled)
            }
        }
        return nil
    }

    /// Returns why a folder can't take `name`, `nil` when it can.
    ///
    /// A renamed folder's connections take the new name with it, so none of them may clash with another connection.
    ///
    /// - Parameters:
    ///   - name: The folder's name as it is kept (``folderName(from:)``).
    ///   - renaming: The folder renamed, `nil` for a new one.
    ///   - connections: Every connection.
    ///   - folders: The folders there are.
    /// - Returns: The problem.
    package static func folderProblem(
        _ name: String,
        renaming: String? = nil,
        connections: [Connection],
        folders: [String]
    ) -> ConnectionFolderProblem? {
        if isReserved(name) { return .reserved(name) }
        if let other = connections.first(where: {
            $0.folder == nil && $0.name.caseInsensitiveCompare(name) == .orderedSame
        }) {
            return .connectionExists(other.name)
        }
        if folders.contains(where: { $0 != renaming && $0.caseInsensitiveCompare(name) == .orderedSame }) {
            return .folderExists(name)
        }
        guard let renaming else { return nil }
        let others = connections.filter { $0.folder != renaming }
        for member in connections where member.folder == renaming {
            let renamed = full(member.shortName, in: name)
            if let problem = problem(naming: renamed, kind: member.kind, among: others, folders: []) {
                return .member(problem)
            }
        }
        return nil
    }

    /// Returns why the connection `name` can't move to `folder`, `nil` when it can.
    ///
    /// - Parameters:
    ///   - name: The connection's full name.
    ///   - folder: The folder it goes to, `nil` for the top level.
    ///   - connections: Every connection, itself among them.
    ///   - folders: The folders there are.
    /// - Returns: The problem.
    package static func moveProblem(
        of name: String,
        to folder: String?,
        connections: [Connection],
        folders: [String]
    ) -> ConnectionNameProblem? {
        guard let connection = connections.first(where: { $0.name == name }) else { return nil }
        let moved = full(connection.shortName, in: folder)
        guard moved != name else { return nil }
        return problem(
            naming: moved,
            kind: connection.kind,
            among: connections.filter { $0.name != name },
            folders: folders
        )
    }

    /// Returns the first connection of `folder` that can't move up to the top level as the folder goes, and why.
    ///
    /// - Parameters:
    ///   - folder: The folder.
    ///   - connections: Every connection.
    ///   - folders: The folders there are.
    /// - Returns: The connection's name in the folder and the problem, `nil` when all can move.
    package static func removalProblem(
        of folder: String,
        connections: [Connection],
        folders: [String]
    ) -> (name: String, problem: ConnectionNameProblem)? {
        var others = connections.filter { $0.folder != folder }
        let rest = folders.filter { $0 != folder }
        for member in connections where member.folder == folder {
            let moved = Connection(name: member.shortName, kind: member.kind)
            if let problem = problem(naming: moved.name, kind: member.kind, among: others, folders: rest) {
                return (member.shortName, problem)
            }
            others.append(moved)
        }
        return nil
    }

    /// Returns the first pair of `connections` that a tool's name or an agent can't tell apart, `nil` when there is
    /// none: one outside folders named like a folder, or two that agents spell alike (``flat(_:)``).
    ///
    /// What reads a tool's name relies on this, so it holds for whatever wrote the file, not only Drakkar's forms.
    package static func clash(in connections: [Connection]) -> ConnectionNameProblem? {
        var folders: [String: String] = [:]
        for connection in connections {
            guard let folder = connection.folder else { continue }
            folders[folder.lowercased()] = folders[folder.lowercased()] ?? folder
        }
        if let top = connections.first(where: { $0.folder == nil && folders[$0.name.lowercased()] != nil }) {
            return .folderExists(folders[top.name.lowercased()] ?? top.name)
        }
        var spelled: [String: String] = [:]
        for connection in connections where connection.kind != .secret {
            let key = flat(connection.name)
            if let other = spelled[key] { return .sameForAgents(other: other, as: key) }
            spelled[key] = connection.name
        }
        return nil
    }

    /// Whether `name` is Drakkar's own, whatever its case.
    package static func isReserved(_ name: String) -> Bool {
        name.caseInsensitiveCompare(reserved) == .orderedSame
    }
}

/// Why a folder can't take a name.
package enum ConnectionFolderProblem: Sendable, Hashable, CustomStringConvertible {
    case reserved(String)
    /// A connection outside folders has it.
    case connectionExists(String)
    case folderExists(String)
    /// One of the folder's connections can't take the new name.
    case member(ConnectionNameProblem)

    /// The reason, starting in lowercase, as the name field shows it.
    package var description: String {
        switch self {
        case .reserved(let name): "\(name) is Drakkar’s own name"
        case .connectionExists(let name): "there is already a connection \(name)"
        case .folderExists(let name): "there is already a folder \(name)"
        case .member(let problem): problem.description
        }
    }
}

/// A connection that took a new full name, as a rename, a move or its folder's rename gives it.
package struct ConnectionRename: Sendable, Hashable, Codable {
    package var from: String
    package var to: String

    package init(from: String, to: String) {
        self.from = from
        self.to = to
    }
}

/// Why a connection can't take a full name.
package enum ConnectionNameProblem: Sendable, Hashable, CustomStringConvertible {
    /// Another connection at the top level has it.
    case connectionExists(String)
    /// A folder has it, so a connection at the top level can't.
    case folderExists(String)
    /// Drakkar's own server has it.
    case reserved(String)
    /// The folder already holds a connection of that name.
    case folderHas(folder: String, name: String)
    /// Agents would see it as another connection's name.
    case sameForAgents(other: String, as: String)
    /// Scripts would get it under another plain secret's env name.
    case sameEnv(other: String, env: String)

    /// The reason, starting in lowercase, to follow `Couldn’t save: ` and the like.
    package var description: String {
        switch self {
        case .connectionExists(let name): "there is already a connection named \(name)"
        case .folderExists(let name): "there is already a folder named \(name)"
        case .reserved(let name): "\(name) is Drakkar’s own name"
        case .folderHas(let folder, let name): "\(folder) already has \(name)"
        case .sameForAgents(let other, let spelled): "\(other) already reaches agents as \(spelled)"
        case .sameEnv(let other, let env): "\(other) already reaches scripts as \(env)"
        }
    }
}
