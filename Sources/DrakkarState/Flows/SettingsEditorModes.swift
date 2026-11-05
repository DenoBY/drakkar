/// The modes picked in the file editor of a Settings page, each file or line by its key, until Drakkar quits.
///
/// It lives in the page's state: the editor's view goes with each change of file.
package final class SettingsEditorModes {
    private var modes: [String: MarkdownViewMode] = [:]

    package init() {}

    /// The mode picked for `key`; `nil` when none was or when there is no key.
    package func mode(of key: String?) -> MarkdownViewMode? {
        key.flatMap { modes[$0] }
    }

    /// Keeps the mode picked for `key`; without a key nothing is kept.
    package func remember(_ mode: MarkdownViewMode, of key: String?) {
        if let key { modes[key] = mode }
    }
}
