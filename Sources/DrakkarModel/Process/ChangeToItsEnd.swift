/// Waits for the real outcome of a change, even when the caller is cancelled.
///
/// A change sent to a machine's host runs there to its end whatever the client does; cleaning up what it works on
/// as soon as the caller is cancelled would race it. The change runs in a task of its own, which the caller's
/// cancellation does not reach.
///
/// - Parameter change: The change.
/// - Returns: What the change returned.
/// - Throws: What the change threw, never `CancellationError` from the caller.
package func toItsEnd<Result: Sendable>(_ change: @escaping @Sendable () async throws -> Result) async throws -> Result
{
    try await Task { try await change() }.value
}
