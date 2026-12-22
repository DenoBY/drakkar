import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

// MARK: - Context menu

extension CodeTextView {
    /// Shows the editor's menu at a window point.
    func showContextMenu(at windowPoint: NSPoint) {
        guard let window else { return }
        window.makeFirstResponder(self)
        let menu = PopupMenu(contextMenuEntries(), width: Metrics.rowMenuWidth)
        menu.show(in: window, anchor: nil, placement: .at(windowPoint))
    }

    /// Rows of the context menu: editing, finding, then the file.
    func contextMenuEntries() -> [MenuEntry] {
        let context = fileCommands?.codeViewMenuWillOpen()
        let hasSelection = selectedRange().length > 0
        let canPaste = NSPasteboard.general.canReadObject(forClasses: [NSString.self], options: nil)
        var entries: [MenuEntry] = [
            menuItem("Cut", key: "⌘X", isEnabled: isEditable && hasSelection) { $0.cut(nil) },
            menuItem("Copy", key: "⌘C", isEnabled: hasSelection) { $0.copy(nil) },
            menuItem("Paste", key: "⌘V", isEnabled: isEditable && canPaste) { $0.paste(nil) },
            .divider,
        ]
        if let context {
            entries += [
                menuItem(AskPanelText.askAbout(context.askLines), key: context.askKeys) {
                    $0.fileCommands?.codeViewAsk()
                },
                .divider,
            ]
        }
        if context?.hasDefinition == true {
            entries.append(
                menuItem("Go to definition") {
                    $0.fileCommands?.codeViewGoToDefinition(at: $0.selectedRange().location)
                }
            )
        }
        entries += [
            menuItem("Find…", key: "⌘F") { $0.fileCommands?.codeViewFind(replace: false) },
            menuItem("Replace…", key: context?.replaceKeys, isEnabled: isEditable) {
                $0.fileCommands?.codeViewFind(replace: true)
            },
        ]
        guard let context else { return entries }
        entries.append(.divider)
        if context.review != .unavailable {
            let changed = context.review == .changed
            let hint = changed ? nil : "No changes in this file"
            entries.append(
                menuItem("Open in Review", hint: hint, isEnabled: changed) {
                    $0.fileCommands?.codeViewOpenInReview()
                }
            )
        }
        let path = context.path
        let copyPath = MenuItem("Copy path", hint: path) { [weak self] in
            CopyNotice.copy(path, as: .path, in: self?.window)
        }
        entries.append(.item(copyPath))
        return entries
    }

    /// A menu row that runs `action` on this view, if it is still there.
    private func menuItem(
        _ title: String,
        key: String? = nil,
        hint: String? = nil,
        isEnabled: Bool = true,
        action: @escaping (CodeTextView) -> Void
    ) -> MenuEntry {
        var item = MenuItem(title, key: key, hint: hint) { [weak self] in self.map(action) }
        item.isEnabled = isEnabled
        return .item(item)
    }
}
