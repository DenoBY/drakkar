import Foundation

/// Sends the outcome a store keeps in a slot, such as ``ReviewStore/notice``, to the notice center.
///
/// The slot stays where the store gathers its outcome, and its readers read it as the result of an
/// operation; only what it holds at the next turn of the main actor is sent, so an outcome rewritten in the
/// same turn goes once. `nil` is never sent. While ``hold()`` is on, nothing goes; at the last
/// ``release()`` the slot is sent only when it holds something else than when the hold began: the slot
/// keeps the outcome already sent, and putting it back must not send it again.
final class NoticeRelay<Value: Hashable> {
    /// Sends an outcome to the notice center.
    private let send: (Value) -> Void
    /// What the slot holds now.
    private var current: Value?
    /// The send waiting for the next turn, by number; `nil` when none waits.
    private var scheduled: Int?
    private var sends = 0
    /// The task of the latest send scheduled for the next turn; awaiting it waits that turn out.
    private(set) var sending: Task<Void, Never>?
    private var holds = 0
    /// What the slot held as the outermost hold began.
    private var heldFrom: Value?

    /// - Parameter send: Sends an outcome to the notice center.
    init(send: @escaping (Value) -> Void) {
        self.send = send
    }

    /// Answers the slot changing from `old` to `value`: sends it at the next turn.
    ///
    /// An outcome still waiting for its turn goes now when the slot is cleared: clearing makes room for the
    /// next operation's result, not away with the last one.
    func changed(to value: Value?, from old: Value?) {
        current = value
        guard value != nil else {
            if scheduled != nil, holds == 0, let old {
                scheduled = nil
                send(old)
            }
            return
        }
        guard holds == 0 else { return }
        schedule()
    }

    /// Drops the send waiting for its turn: the slot's outcome was taken into another one, such as a carry
    /// counted in the merged notice.
    func discard() {
        scheduled = nil
    }

    /// Stops sending until the matching ``release()``; an outcome waiting for its turn goes first.
    func hold() {
        if holds == 0 {
            flush()
            heldFrom = current
        }
        holds += 1
    }

    /// Ends a ``hold()``; the last one sends the slot at the next turn when it changed since the hold began.
    func release() {
        holds -= 1
        guard holds == 0 else { return }
        defer { heldFrom = nil }
        guard current != nil, current != heldFrom else { return }
        schedule()
    }

    private func schedule() {
        guard scheduled == nil else { return }
        sends += 1
        let number = sends
        scheduled = number
        sending = Task { [weak self] in self?.fire(number) }
    }

    /// Sends the outcome waiting for its turn now.
    private func flush() {
        guard scheduled != nil else { return }
        scheduled = nil
        if let current { send(current) }
    }

    private func fire(_ number: Int) {
        guard scheduled == number else { return }
        scheduled = nil
        guard holds == 0, let current else { return }
        send(current)
    }
}
