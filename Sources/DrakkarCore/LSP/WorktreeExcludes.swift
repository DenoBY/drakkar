import DrakkarModel
import Foundation

/// Tells language servers to skip the agents' in-repository worktrees.
///
/// An agent's copy folder, such as `.claude/worktrees/<name>`, holds full copies of the code; a server that
/// indexes them finds every symbol several times. Only servers with a documented exclude setting get one;
/// servers without one (typescript-language-server, for example) index the copies.
package enum WorktreeExcludes {
    /// Returns the folders of the repository that hold worktrees, relative to the root: the agents' own
    /// copy folders and the folder workspaces lived in before the workspace root moved out.
    package static func folders(agents: AgentRegistry) -> [String] {
        agents.copyFolders + [".worktrees"]
    }

    /// intelephense's own `files.exclude` (1.18), which a list of ours would replace.
    package static let intelephenseDefaults: [JSONValue] = [
        "**/.git/**", "**/.svn/**", "**/.hg/**", "**/CVS/**", "**/.DS_Store/**", "**/node_modules/**",
        "**/bower_components/**", "**/vendor/**/{Tests,tests}/**", "**/.history/**", "**/vendor/**/vendor/**",
    ]

    /// One list setting that gets the folders.
    private struct ListSetting {
        enum Place { case initializationOptions, settings }

        var place: Place
        var path: [String]
        var items: [JSONValue]
        /// The server's own list, which ours replaces when the user has none; `nil` sends nothing then.
        var defaults: [JSONValue]?
    }

    /// The server's `initializationOptions` and `settings` with the folders added to its exclude list.
    ///
    /// A list the user already has keeps its items and gains the folders. Without one, the server's
    /// own default list is sent with them, since any list replaces the default; pyright gets none, as
    /// its default `**/.*` already skips both folders and a list would turn off its virtualenv skipping.
    ///
    /// - Parameters:
    ///   - executable: The server's command, a name or a path.
    ///   - initializationOptions: The options from the configs, placeholders expanded.
    ///   - settings: The settings from the configs, placeholders expanded.
    ///   - folders: The folders to skip (``folders(agents:)``).
    /// - Returns: Both, with the folders in the server's own place.
    package static func applied(
        forExecutable executable: String,
        initializationOptions: JSONValue?,
        settings: JSONValue?,
        folders: [String]
    ) -> (initializationOptions: JSONValue?, settings: JSONValue?) {
        var result = (initializationOptions: initializationOptions, settings: settings)
        for setting in lists(forExecutable: executable, settings: settings, folders: folders) {
            switch setting.place {
            case .initializationOptions:
                result.initializationOptions = adding(setting, to: result.initializationOptions)
            case .settings:
                result.settings = adding(setting, to: result.settings)
            }
        }
        return result
    }

    private static func lists(forExecutable executable: String, settings: JSONValue?, folders: [String])
        -> [ListSetting]
    {
        switch (executable as NSString).lastPathComponent {
        case "intelephense":
            let globs: [JSONValue] = folders.map { .string("**/\($0)/**") }
            return [
                ListSetting(
                    place: .settings,
                    path: ["intelephense", "files", "exclude"],
                    items: globs,
                    defaults: intelephenseDefaults
                )
            ]
        case "pyright-langserver":
            let globs: [JSONValue] = folders.map { .string("**/\($0)") }
            return [
                ListSetting(place: .settings, path: ["python", "analysis", "exclude"], items: globs, defaults: nil)
            ]
        case "basedpyright-langserver":
            // basedpyright reads `basedpyright.analysis` when the user has it, else `python.analysis`,
            // and adds its default excludes to any list.
            let section = settings?.value(atPath: "basedpyright.analysis") != nil ? "basedpyright" : "python"
            let globs: [JSONValue] = folders.map { .string("**/\($0)") }
            return [ListSetting(place: .settings, path: [section, "analysis", "exclude"], items: globs, defaults: [])]
        case "gopls":
            let filters: [JSONValue] = folders.map { .string("-\($0)") }
            return [
                ListSetting(
                    place: .initializationOptions,
                    path: ["directoryFilters"],
                    items: filters,
                    defaults: ["-**/node_modules"]
                )
            ]
        case "rust-analyzer":
            let dirs: [JSONValue] = folders.map { .string($0) }
            var lists = [
                ListSetting(place: .initializationOptions, path: ["files", "excludeDirs"], items: dirs, defaults: [])
            ]
            // With settings, Drakkar sends didChangeConfiguration and rust-analyzer pulls its
            // `rust-analyzer` section, which replaces the initialization options: the folders go there too.
            if settings != nil {
                lists.append(
                    ListSetting(
                        place: .settings,
                        path: ["rust-analyzer", "files", "excludeDirs"],
                        items: dirs,
                        defaults: []
                    )
                )
            }
            return lists
        default:
            return []
        }
    }

    private static func adding(_ setting: ListSetting, to value: JSONValue?) -> JSONValue? {
        let list: [JSONValue]
        if value?.value(atPath: setting.path.joined(separator: "."))?.arrayValue != nil {
            list = setting.items
        } else if let defaults = setting.defaults {
            list = defaults + setting.items
        } else {
            return value
        }
        let addition = setting.path.reversed().reduce(JSONValue.array(list)) { inner, key in .object([key: inner]) }
        return (value ?? [:]).merging(addition)
    }
}

extension JSONValue {
    /// This value with `addition` merged in.
    ///
    /// Objects merge member by member, arrays as a union in order (this value's items first),
    /// anything else keeps this value. A user's `lsp.json` entry thus keeps its own settings and
    /// gains the exclude.
    package func merging(_ addition: JSONValue?) -> JSONValue {
        guard let addition else { return self }
        switch (self, addition) {
        case (.object(let own), .object(let extra)):
            var merged = own
            for (key, value) in extra {
                merged[key] = own[key].map { $0.merging(value) } ?? value
            }
            return .object(merged)
        case (.array(let own), .array(let extra)):
            return .array(own + extra.filter { !own.contains($0) })
        default:
            return self
        }
    }
}
