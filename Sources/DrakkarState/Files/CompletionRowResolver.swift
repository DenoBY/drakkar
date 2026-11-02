import DrakkarCore

/// Asks the server about the completion row the user selects, once for each row of a list.
///
/// A row is identified by its index in the server's list, which stays put while typing filters it.
/// An answer reaches `onAnswer` only while its row is still the selected one of the same list.
package final class CompletionRowResolver {
    private struct Pending {
        let row: Int
        let answer: Task<CompletionItem, Never>
    }

    private let ask: @MainActor (CompletionItem) async -> CompletionItem
    private let onAnswer: @MainActor (_ row: Int, _ item: CompletionItem) -> Void
    private let pause: Duration
    private var pending: Pending?
    /// Rows the server answered, a failure included: selecting one again asks nothing.
    private var answered: Set<Int> = []

    /// Creates the resolver of one editor.
    ///
    /// - Parameters:
    ///   - pause: How long a row stays selected before the server is asked, so that holding an arrow
    ///     does not ask about every row it passes.
    ///   - ask: Sends `completionItem/resolve`; returns the item unchanged when that fails.
    ///   - onAnswer: Takes the answer for the row still selected.
    package init(
        pause: Duration = .milliseconds(60),
        ask: @escaping @MainActor (CompletionItem) async -> CompletionItem,
        onAnswer: @escaping @MainActor (_ row: Int, _ item: CompletionItem) -> Void
    ) {
        self.pause = pause
        self.ask = ask
        self.onAnswer = onAnswer
    }

    /// Notes the row now selected, dropping the request of the row it replaces.
    ///
    /// A row left before its answer came is asked about again when selected again: that answer is gone.
    package func select(row: Int, item: CompletionItem) {
        guard pending?.row != row else { return }
        pending?.answer.cancel()
        pending = nil
        guard item.detail.isEmpty, !item.isResolved, !answered.contains(row) else { return }
        let answer = Task { [pause, ask] in
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled else { return item }
            return await ask(item)
        }
        pending = Pending(row: row, answer: answer)
        Task { [weak self] in
            let resolved = await answer.value
            // Re-check after await: the row may have lost the selection or the list may have closed.
            guard let self, self.pending?.answer == answer else { return }
            self.pending = nil
            self.answered.insert(row)
            self.onAnswer(row, resolved)
        }
    }

    /// Returns the item to insert for a row, filled with its auto-import edits.
    ///
    /// Waits for the answer already on its way rather than asking again, and asks nothing about a row
    /// already resolved. The answer goes to the caller alone, so it survives ``reset()``.
    package func itemForInsertion(row: Int, item: CompletionItem) -> Task<CompletionItem, Never> {
        if let pending, pending.row == row {
            self.pending = nil
            return pending.answer
        }
        return Task { [ask] in
            item.isResolved || !item.additionalTextEdits.isEmpty ? item : await ask(item)
        }
    }

    /// Forgets the list: it closed or the server sent another, whose rows share these indexes.
    package func reset() {
        pending?.answer.cancel()
        pending = nil
        answered = []
    }
}
