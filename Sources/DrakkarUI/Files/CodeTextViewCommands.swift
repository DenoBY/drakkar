import AppKit
import DrakkarCore
import DrakkarState

/// The command of the code view that every owner carries out.
@MainActor
protocol CodeTextViewSaving: AnyObject {
    /// ⌘S, as File › Save has it.
    func codeViewSave()
}

/// The rest of the code view's commands, which a file's editor carries out: an owner that only saves, as an editor
/// of Settings, leaves the view's find, completion, definitions and the context menu's file items off.
@MainActor
protocol CodeTextViewCommands: CodeTextViewSaving {
    /// ⌘F; with `replace`, ⌘R.
    func codeViewFind(replace: Bool)
    /// ⌘G and ⇧⌘G.
    func codeViewFindNext(backwards: Bool)
    /// Esc when no popup of the view is open; true when it closed something (the find bar).
    func codeViewCancel() -> Bool
    /// The context menu's "Go to definition" at a text offset.
    func codeViewGoToDefinition(at offset: Int)
    /// The mouse moved over the text or ⌘ changed: the character under the mouse, `nil` off the text.
    func codeViewHover(at offset: Int?, isCommandDown: Bool)
    /// ⌘-click on a character; true when it went to a definition, false leaves the click to the text.
    func codeViewCommandClick(at offset: Int) -> Bool
    /// A key the completion list may want: ↑ ↓ ↵ ⇥ Esc; true when it was taken.
    func codeViewCompletionKey(_ key: CodeTextView.CompletionKey) -> Bool
    /// ⌃Space.
    func codeViewRequestCompletion()
    /// ⇥ while a snippet's placeholders are active; true when it moved.
    func codeViewNextPlaceholder() -> Bool
    /// The context menu is opening: what it offers for the file.
    func codeViewMenuWillOpen() -> CodeMenuContext
    /// Open in Review from the context menu.
    func codeViewOpenInReview()
    /// Ask about lines or Ask about file from the context menu.
    func codeViewAsk()
    /// The text gave up the keyboard focus: another pane, tab or window took it.
    func codeViewFocusLost()
}

/// The file side of the editor's context menu: what only the pane knows.
struct CodeMenuContext {
    /// Open in Review, by how the file stands in git.
    enum Review {
        /// Not a git repository: the menu has no such item.
        case unavailable
        /// Shown but disabled: nothing to review in this file.
        case unchanged
        case changed
    }

    /// The file's language server finds definitions.
    var hasDefinition = false
    var review = Review.unavailable
    /// Absolute path of the file, for Copy path.
    var path: String
    /// The shortcut Settings › Keymap gives Replace.
    var replaceKeys: String?
    /// The lines Ask about lines names, `nil` for Ask about file.
    var askLines: ClosedRange<Int>?
    /// The shortcut Settings › Keymap gives Ask.
    var askKeys: String?
}

/// The editor's menu commands, for the app menu's Save and Find items.
@MainActor
@objc package protocol EditorMenuCommands {
    /// File › Save (⌘S).
    func saveFile(_ sender: Any?)
    /// Edit › Find… (⌘F).
    func findInFile(_ sender: Any?)
    /// Edit › Replace… (⌘R).
    func replaceInFile(_ sender: Any?)
}
