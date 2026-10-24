/// When a dialog that reads what it shows opens: once that is read, so it opens at its full size instead of
/// growing a moment later, or after ``grace`` when reading takes longer, showing that it is still reading.
package enum DialogOpening {
    /// The longest a dialog waits for its content before it opens without it.
    package static let grace: Duration = .milliseconds(300)

    /// Waits until `load` has finished or `limit` has passed, whichever comes first; `load` goes on either way.
    package static func wait(for load: Task<Void, Never>, upTo limit: Duration = grace) async {
        // `Task.value` ignores cancellation: either task ends the stream, and the other is left to run out.
        let (ended, end) = AsyncStream.makeStream(of: Never.self)
        Task {
            await load.value
            end.finish()
        }
        let timer = Task {
            try? await Task.sleep(for: limit)
            end.finish()
        }
        for await _ in ended {}
        timer.cancel()
    }
}
