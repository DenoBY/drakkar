#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The arguments of a `save_workspace_settings` call: what to change, checked for shape.
package struct WorkspaceSettingsArguments: Sendable, Hashable {
    /// The project of a folder of several repositories whose settings change, as the agent named it; `nil`
    /// for the caller's project, or the folder itself.
    package var project: String?
    /// The setup command, normalized as Drakkar keeps commands.
    package var setup: WorkspaceConfigChange<String>
    /// The teardown command, normalized as Drakkar keeps commands.
    package var teardown: WorkspaceConfigChange<String>
    /// The full setup command, sent as `full_setup`, normalized as Drakkar keeps commands.
    package var fullSetup: WorkspaceConfigChange<String>
    /// The new copied lines, trimmed, without repeats; never `.clear`.
    package var copy: WorkspaceConfigChange<[String]>
    /// The new synced lines, normalized, without repeats: sent with `copy` as `{"path", "mode":
    /// "sync"}`; empty when `copy` is `.unchanged`.
    package var synced: [String]
    /// The lines the agent asks every machine of the project to keep the same, sent as `shared`: a synced one
    /// normalized, without repeats; each waits for the user's Allow.
    package var shared: [CopyRow]

    package init(
        project: String? = nil,
        setup: WorkspaceConfigChange<String> = .unchanged,
        teardown: WorkspaceConfigChange<String> = .unchanged,
        fullSetup: WorkspaceConfigChange<String> = .unchanged,
        copy: WorkspaceConfigChange<[String]> = .unchanged,
        synced: [String] = [],
        shared: [CopyRow] = []
    ) {
        self.project = project
        self.setup = setup
        self.teardown = teardown
        self.fullSetup = fullSetup
        self.copy = copy
        self.synced = synced
        self.shared = shared
    }

    /// Reads the arguments of a `save_workspace_settings` call.
    ///
    /// A field left out, or `null`, is `.unchanged`; a blank command is `.clear`.
    ///
    /// - Parameter arguments: The call's `arguments` as the agent sent them.
    /// - Returns: The changes, or what is wrong with them.
    package static func parse(_ arguments: [String: JSONValue]) -> Result<WorkspaceSettingsArguments, ParseError> {
        let known: Set = ["project", "setup", "full_setup", "teardown", "copy", "shared"]
        if let unknown = arguments.keys.sorted().first(where: { !known.contains($0) }) {
            return .failure(
                ParseError(
                    "`\(unknown)` is not a workspace setting: pass setup, full_setup, teardown, copy or shared."
                )
            )
        }
        do {
            let list = try copyList(arguments["copy"])
            let shared = try sharedList(arguments["shared"])
            let project = try projectName(arguments["project"])
            var parsed = WorkspaceSettingsArguments(
                setup: try command("setup", in: arguments),
                teardown: try command("teardown", in: arguments),
                fullSetup: try command("full_setup", in: arguments),
                copy: list.map { .set($0.copied) } ?? .unchanged,
                synced: list?.synced ?? [],
                shared: shared
            )
            if parsed == WorkspaceSettingsArguments() {
                return .failure(ParseError("Pass at least one of setup, full_setup, teardown, copy or shared."))
            }
            parsed.project = project
            return .success(parsed)
        } catch {
            return .failure(error)
        }
    }

    /// Reads the `project` argument of a workspace settings tool: a project's name, trimmed; `nil` when it
    /// is left out, `null` or blank.
    ///
    /// - Parameter value: The argument as the agent sent it.
    /// - Returns: The name, or what is wrong with it.
    package static func project(_ value: JSONValue?) -> Result<String?, ParseError> {
        do {
            return .success(try projectName(value))
        } catch {
            return .failure(error)
        }
    }

    private static func projectName(_ value: JSONValue?) throws(ParseError) -> String? {
        guard let value, !value.isNull else { return nil }
        guard let text = value.stringValue else {
            throw ParseError("`project` must be a string: a project's name, as workspace_info lists it.")
        }
        let name = text.trimming(.whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    private static func command(_ key: String, in arguments: [String: JSONValue]) throws(ParseError)
        -> WorkspaceConfigChange<String>
    {
        guard let value = arguments[key], !value.isNull else { return .unchanged }
        guard let text = value.stringValue else { throw ParseError("`\(key)` must be a string, \"\" for none.") }
        return WorkspaceConfig.normalizedCommand(text).map { .set($0) } ?? .clear
    }

    /// The copied and synced lines of `copy`; `nil` when it is left out.
    private static func copyList(_ value: JSONValue?) throws(ParseError) -> (copied: [String], synced: [String])? {
        guard let value, !value.isNull else { return nil }
        guard let items = value.arrayValue else {
            throw ParseError("`copy` must be an array of patterns, such as [\".env*\", \"vendor/\"].")
        }
        var copied: [String] = []
        var synced: [String] = []
        for (index, item) in items.enumerated() {
            let (text, mode) = try entry(item, place: "copy[\(index)]")
            let pattern = text.trimming(.whitespacesAndNewlines)
            try check(pattern, place: "copy[\(index)]")
            switch mode {
            case .copy:
                if !copied.contains(pattern) { copied.append(pattern) }
            case .sync:
                let path = WorkspaceCopyList.normalizedPath(pattern)
                if !synced.contains(path) { synced.append(path) }
            }
        }
        return (copied, synced)
    }

    /// The lines of `shared`, each with its mode; none when it is left out.
    private static func sharedList(_ value: JSONValue?) throws(ParseError) -> [CopyRow] {
        guard let value, !value.isNull else { return [] }
        guard let items = value.arrayValue else {
            throw ParseError(
                "`shared` must be an array of entries, such as [{\"path\": \"docs/\", \"mode\": \"sync\"}]."
            )
        }
        var rows: [CopyRow] = []
        for (index, item) in items.enumerated() {
            let (text, mode) = try entry(item, place: "shared[\(index)]")
            let pattern = text.trimming(.whitespacesAndNewlines)
            try check(pattern, place: "shared[\(index)]")
            let row = CopyRow(path: mode == .sync ? WorkspaceCopyList.normalizedPath(pattern) : pattern, mode: mode)
            // One path named twice, in either mode, is one line: the one named last.
            rows.removeAll { WorkspaceCopyList.normalizedPath($0.path) == WorkspaceCopyList.normalizedPath(row.path) }
            rows.append(row)
        }
        return rows
    }

    /// The path and mode of one entry of `copy`: a string is copy; an agent still on the old names may
    /// send `copied` or `synced`.
    private static func entry(_ item: JSONValue, place: String) throws(ParseError) -> (String, CopyMode) {
        if let text = item.stringValue { return (text, .copy) }
        let shape = "\(place) must be a string or {\"path\": \"…\", \"mode\": \"copy\" or \"sync\"}."
        guard let object = item.objectValue, Set(object.keys).isSubset(of: ["path", "mode"]),
            let path = object["path"]?.stringValue
        else { throw ParseError(shape) }
        guard let mode = object["mode"]?.stringValue.flatMap(CopyMode.init(name:)) else {
            throw ParseError(shape)
        }
        return (path, mode)
    }

    private static func check(_ pattern: String, place: String) throws(ParseError) {
        guard !pattern.isEmpty else { throw ParseError("\(place) is empty.") }
        let namesOneAtRoot = pattern.dropFirst().split(separator: "/").count == 1
        let isDiskPath = pattern.hasPrefix("/") && !namesOneAtRoot
        if isDiskPath || pattern.hasPrefix("~") {
            throw ParseError("\(place) must be relative to the project root, such as `vendor/`.")
        }
        if pattern.split(separator: "/").contains("..") {
            throw ParseError("\(place) must stay inside the project: `..` is not allowed.")
        }
        // A copy pattern reaches git's arguments, where a word starting with `-` must never read as an option.
        if pattern.hasPrefix("-") {
            throw ParseError("\(place) must be a pattern, not an option starting with `-`.")
        }
    }
}
