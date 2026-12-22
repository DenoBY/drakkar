import DrakkarModel
import Foundation

extension ConnectionsStore {
    /// The automations with a tool of the connection on, or taking its secret, by their names.
    package func automations(using name: String) -> [String] {
        users(of: name).map(\.name)
    }

    /// The automations that lose a connection they use once the bindings are `bindings`: those it no longer reaches.
    ///
    /// - Parameters:
    ///   - bindings: The bindings after the change.
    ///   - renames: The connections that take new names in the change, such as one moved into a folder.
    /// - Returns: The automations, each once.
    package func automations(
        losingWith bindings: ConnectionBindings,
        renames: [ConnectionRename] = []
    ) -> [Automation] {
        let newNames = Dictionary(renames.map { ($0.from, $0.to) }) { first, _ in first }
        var seen = Set<UUID>()
        var losing: [Automation] = []
        for name in snapshot.entries.map(\.name) {
            let after = bindings.binding(of: newNames[name] ?? name)
            for automation in users(of: name) where !seen.contains(automation.id) {
                let reach = ConnectionReach.project(automation.projectPath)
                guard snapshot.reaches(name, as: reach), !reach.reaches(after) else { continue }
                seen.insert(automation.id)
                losing.append(automation)
            }
        }
        return losing
    }

    /// The automations that lose the connection `name` once it moves to `folder`: those it reaches now and its binding
    /// there, the folder's with its own, keeps out.
    ///
    /// - Parameters:
    ///   - name: The connection.
    ///   - folder: The folder it goes to, `nil` for the top level.
    /// - Returns: The automations.
    package func automations(losing name: String, movingTo folder: String?) -> [Automation] {
        let after = (folder.map(snapshot.bindings.folder) ?? .none).union(snapshot.bindings.own(name))
        return users(of: name).filter { automation in
            let reach = ConnectionReach.project(automation.projectPath)
            return snapshot.reaches(name, as: reach) && !reach.reaches(after)
        }
    }

    /// The automations that use the connection `name`, each with its folder's slug, which names its machine.
    package func automationUsers(of name: String) -> [(name: String, slug: String)] {
        entries(using: name).compactMap { entry in entry.automation.map { ($0.name, entry.slug) } }
    }

    /// The automations that use the connection `name`.
    func users(of name: String) -> [Automation] {
        entries(using: name).compactMap(\.automation)
    }

    /// The automations of this Mac that use the connection `name`, by their names.
    func macAutomations(using name: String) -> [String] {
        let entries = app?.automationsOfConnections.ownEntries ?? []
        return entries.compactMap(\.automation).filter { Self.uses($0, name) }.map(\.name)
    }

    /// The connections `automation` uses, with a tool on or taking its secret, by their names.
    package func connections(usedBy automation: Automation) -> [String] {
        snapshot.entries.map(\.name).filter { Self.uses(automation, $0) }
    }

    func entries(using name: String) -> [AutomationEntry] {
        (app?.automationsOfConnections.entries ?? []).filter { entry in
            entry.automation.map { Self.uses($0, name) } ?? false
        }
    }

    /// Whether `automation` has a tool of the connection `name` on or takes it as a secret.
    static func uses(_ automation: Automation, _ name: String) -> Bool {
        let prefix = "\(name)."
        let secret = AutomationToolName.secret(name).name
        return automation.tools.contains { $0.hasPrefix(prefix) || $0 == secret }
    }

    /// Why the automation stands, `nil` while every connection it uses is there.
    ///
    /// It goes by what the connections are now, so it holds across a relaunch and ends when the connection is back or
    /// the automation no longer uses it.
    ///
    /// - Parameter automation: The automation.
    /// - Returns: `connection tracker deleted`, `primrose.landing is bound to Primrose and Shop`, or
    ///   `ZABBIX_TOKEN isn't bound to Primrose` for one bound to no one.
    package func stopReason(of automation: Automation) -> String? {
        guard isRead else { return nil }
        if let missing = missingConnection(of: automation) { return "connection \(missing) deleted" }
        guard let bound = snapshot.unreachable(tools: automation.tools, projectPath: automation.projectPath),
            let project = automation.projectPath
        else { return nil }
        let names = bindingNames(of: bound.binding)
        guard !names.isEmpty else { return "\(bound.connection) isn't bound to \(projectName(at: project))" }
        return "\(bound.connection) is bound to \(Self.sentence(names))"
    }

    func missingConnection(of automation: Automation) -> String? {
        snapshot.missingConnection(ofTools: automation.tools)
    }

    /// The connections of the automation's tools and secrets that Connections lacks.
    ///
    /// Such a connection was deleted, or renamed outside Drakkar. Empty until the list is read.
    package func missingConnections(of automation: Automation) -> [String] {
        guard isRead else { return [] }
        return snapshot.missingConnections(ofTools: automation.tools)
    }

    /// Whether an agent or an automation of `reach` reaches the connection `name`.
    package func reaches(_ name: String, as reach: ConnectionReach) -> Bool {
        snapshot.reaches(name, as: reach)
    }

    /// Keeps the automations that use renamed connections working: their tools and secret go by the full names.
    func followRenames(_ renames: [ConnectionRename]) async {
        guard let automations = app?.automationsOfConnections, !renames.isEmpty else { return }
        for entry in automations.entries {
            guard var automation = entry.automation else { continue }
            let was = automation
            automation.tools = automation.tools.map { tool in
                if case .secret(let secret)? = AutomationToolName(tool),
                    let rename = renames.first(where: { $0.from == secret })
                {
                    return AutomationToolName.secret(rename.to).name
                }
                guard let rename = renames.first(where: { tool.hasPrefix("\($0.from).") }) else { return tool }
                return "\(rename.to)\(tool.dropFirst(rename.from.count))"
            }
            guard automation != was else { continue }
            do throws(AutomationActionError) {
                try await automations.edit(entry.slug, shown: entry.hash, edits: [.settings(automation)])
            } catch {
                Self.log.error("An automation kept a renamed connection's old name", error: error)
            }
        }
    }
}
