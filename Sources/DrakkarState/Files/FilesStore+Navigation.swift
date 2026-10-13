import DrakkarCore
import Foundation

/// A place in a file, for going back after Go to definition.
package struct EditorLocation: Sendable, Hashable {
    package var copy: URL
    package var path: String
    /// Zero-based line and UTF-16 column.
    package var position: BufferPosition
}

extension FilesStore {
    /// Places visited before each jump, at most this many.
    static let historyLimit = 50

    /// Takes the caret of the active editor, for the status bar.
    package func caretMoved(_ document: EditorDocument, to position: BufferPosition, selection: Int) {
        if document.caret != position { document.caret = position }
        if document.selectionLength != selection { document.selectionLength = selection }
    }

    /// Opens a place and remembers where the caret was, so ⌘[ comes back.
    package func jump(to location: EditorLocation, from origin: EditorLocation?) {
        if let origin {
            history.removeSubrange(min(historyIndex, history.count)...)
            history.append(origin)
            if history.count > Self.historyLimit { history.removeFirst() }
            historyIndex = history.count
        }
        open(location.path, in: location.copy, at: Self.place(location.position))
    }

    /// Goes back (⌘[) or forward (⌘]) through the places Go to definition left.
    package func navigate(back: Bool) {
        if back {
            guard historyIndex > 0 else { return }
            if historyIndex == history.count, let current = currentLocation {
                history.append(current)
            }
            historyIndex -= 1
        } else {
            guard historyIndex + 1 < history.count else { return }
            historyIndex += 1
        }
        let location = history[historyIndex]
        open(location.path, in: location.copy, at: Self.place(location.position))
    }

    /// The caret of the active tab.
    package var currentLocation: EditorLocation? {
        guard let active else { return nil }
        return EditorLocation(copy: active.copy, path: active.path, position: active.caret)
    }

    private static func place(_ position: BufferPosition) -> TextReveal.Place {
        .line(position.line + 1, column: position.column, length: 0)
    }
}
