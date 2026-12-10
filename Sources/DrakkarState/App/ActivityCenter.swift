import DrakkarModel
import Foundation
import Observation

/// The machine a background activity runs on, which the corner's list groups it under.
package enum ActivityMachine: Sendable, Hashable, Comparable {
    case thisMac
    /// A server, by its name.
    case server(String)

    /// `This Mac` or the server's name.
    package var name: String {
        switch self {
        case .thisMac: "This Mac"
        case .server(let name): name
        }
    }

    /// This Mac first, then the servers by name.
    package static func < (lhs: ActivityMachine, rhs: ActivityMachine) -> Bool {
        switch (lhs, rhs) {
        case (.thisMac, .thisMac): false
        case (.thisMac, .server): true
        case (.server, .thisMac): false
        case (.server(let left), .server(let right)): left.localizedStandardCompare(right) == .orderedAscending
        }
    }
}

/// How far a background activity is; an activity without one only runs.
package enum ActivityProgress: Sendable, Hashable {
    /// The share done, 0 to 1: bytes sent, a clone's objects.
    case share(Double)
    /// Steps done of all of them: teardowns, projects.
    case steps(Int, of: Int)

    /// The share of the bar it fills.
    package var fraction: Double {
        switch self {
        case .share(let share): min(max(share, 0), 1)
        case .steps(let done, let total): total > 0 ? min(max(Double(done) / Double(total), 0), 1) : 0
        }
    }

    /// `42%` or `3 of 7`.
    package var text: String {
        switch self {
        case .share: "\(Int((fraction * 100).rounded()))%"
        case .steps(let done, let total): "\(done) of \(total)"
        }
    }
}

/// Who started a background activity: the user's own work leads the corner over what Drakkar does by itself.
package enum ActivityStarter: Sendable, Hashable {
    /// Send, Add to, Move, a setup, an update the user asked for.
    case user
    /// A sync, an update of a server's host.
    case automatic
}

/// What quitting Drakkar does to a background activity, as the quit confirmation tells it beside the activity.
package enum ActivityAfterQuit: Sendable, Hashable {
    /// It stops, and the user starts it again.
    case startsOver
    /// It stops, and its Retry goes on from where it was.
    case resumesOnRetry
    /// It stops, and the next launch catches up by itself.
    case catchesUpOnLaunch
    /// It goes on where it runs, and the next launch picks it up.
    case resumesOnLaunch

    package var words: String {
        switch self {
        case .startsOver: "starts over"
        case .resumesOnRetry: "resumes on Retry"
        case .catchesUpOnLaunch: "catches up on launch"
        case .resumesOnLaunch: "resumes on launch"
        }
    }
}

/// Cancel of a background activity: what stops it, and the reply that tells it stopped.
package struct ActivityCancel {
    /// The reply's title: `Add to HardBox cancelled`.
    package var title: String
    /// The reply's text, such as `Nothing was left on HardBox`.
    package var detail: String?
    /// Stops the activity; it ends itself once stopped.
    package var run: () -> Void

    package init(title: String, detail: String? = nil, run: @escaping () -> Void) {
        self.title = title
        self.detail = detail
        self.run = run
    }
}

/// Something long that runs in the background, which the corner of the status bar shows: a sync, a send, a move.
package struct Activity: Identifiable {
    package let id: UUID
    /// `Adding drakkar to HardBox`.
    package var title: String
    package var machine: ActivityMachine
    /// The project it works on, as its list names it; `nil` for one of a machine, such as a host's update.
    package var place: String?
    /// `129 of 212 MB · 8.3 MB/s`, `packing`; empty for none.
    package var detail: String
    /// `nil` while it only runs: the bar runs a segment.
    package var progress: ActivityProgress?
    package var starter: ActivityStarter
    package var afterQuit: ActivityAfterQuit
    /// `nil` for one that cannot be stopped.
    package var cancel: ActivityCancel?
    /// Opens the sheet that shows it, as a click on its row asks; `nil` for none.
    package var reopen: (() -> Void)?
    /// True while a window of its own shows it, such as Push: the corner leaves it out.
    package var isShownElsewhere: Bool
    /// False for one quitting loses nothing by, such as the update's download, which starts again by itself or by a
    /// click: quitting neither asks about it nor lists it.
    package var asksBeforeQuit: Bool
    package let startedAt: ContinuousClock.Instant
    /// True once it ran past ``ActivityCenter/threshold``: shorter ones never show.
    package fileprivate(set) var isDue = false

    /// `Adding drakkar to HardBox · 42%`, as the tooltip's first line names it.
    package var summary: String {
        progress.map { "\(title) · \($0.text)" } ?? title
    }

    /// True when it leads `other` in the corner: the user's own first, then the earliest, so the bar does not jump.
    package func leads(_ other: Activity) -> Bool {
        if starter != other.starter { return starter == .user }
        return startedAt < other.startedAt
    }
}

/// The background activities of the app, which the corner of every status bar shows and the quit confirmation lists.
///
/// A source begins one as its work starts and ends it on every way out, in a `defer` where it can.
/// One that ends within ``threshold`` never shows; one its own window shows stays out of the corner meanwhile.
@MainActor
@Observable
package final class ActivityCenter {
    /// Every activity under way, in the order they began, those not shown yet among them.
    package private(set) var activities: [Activity] = []
    /// How long an activity runs before it shows.
    @ObservationIgnored package let threshold: Duration
    @ObservationIgnored private let wait: @Sendable (Duration) async -> Void

    /// - Parameters:
    ///   - threshold: How long an activity runs before it shows.
    ///   - wait: Waits out the threshold; returns early when its task is cancelled.
    package init(
        threshold: Duration = .seconds(1),
        wait: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.threshold = threshold
        self.wait = wait
    }

    /// The activities the corner shows: past the threshold, and not shown by a window of their own.
    package var shown: [Activity] {
        activities.filter { $0.isDue && !$0.isShownElsewhere }
    }

    /// The activity whose share the corner's bar shows and its tooltip names first.
    package var main: Activity? {
        shown.min { $0.leads($1) }
    }

    /// The activities that run past the threshold, shown elsewhere or not, whose stop quitting asks about.
    package var running: [Activity] {
        activities.filter { $0.isDue && $0.asksBeforeQuit }
    }

    /// The shown activities by machine, This Mac first, each machine's in the order they began.
    package var byMachine: [(machine: ActivityMachine, activities: [Activity])] {
        let shown = shown
        let machines = Set(shown.map(\.machine)).sorted()
        return machines.map { machine in (machine, shown.filter { $0.machine == machine }) }
    }

    /// Begins an activity; it shows once it ran past the threshold.
    ///
    /// - Returns: What ends it and tells its progress.
    package func begin(
        _ title: String,
        on machine: ActivityMachine,
        place: String? = nil,
        detail: String = "",
        progress: ActivityProgress? = nil,
        by starter: ActivityStarter,
        afterQuit: ActivityAfterQuit,
        cancel: ActivityCancel? = nil,
        reopen: (() -> Void)? = nil,
        isShownElsewhere: Bool = false,
        asksBeforeQuit: Bool = true
    ) -> ActivityHandle {
        var activity = Activity(
            id: UUID(),
            title: title,
            machine: machine,
            place: place,
            detail: detail,
            progress: progress,
            starter: starter,
            afterQuit: afterQuit,
            cancel: cancel,
            reopen: reopen,
            isShownElsewhere: isShownElsewhere,
            asksBeforeQuit: asksBeforeQuit,
            startedAt: .now
        )
        let id = activity.id
        Self.log.info("An activity began \(Self.words(activity))", detail: title)
        if threshold <= .zero {
            activity.isDue = true
        } else {
            Task { [weak self, wait, threshold] in
                await wait(threshold)
                self?.update(id) { $0.isDue = true }
            }
        }
        activities.append(activity)
        return ActivityHandle(center: self, id: id)
    }

    /// Changes what the activity `id` tells; one that ended stays ended.
    package func update(_ id: UUID, _ change: (inout Activity) -> Void) {
        guard let index = activities.firstIndex(where: { $0.id == id }) else { return }
        var activity = activities[index]
        change(&activity)
        activities[index] = activity
    }

    /// Ends the activity `id`; nothing for one ended already.
    package func end(_ id: UUID) {
        guard let activity = activities.first(where: { $0.id == id }) else { return }
        activities.removeAll { $0.id == id }
        let seconds = (ContinuousClock.now - activity.startedAt).components.seconds
        Self.log.info("An activity ended after \(seconds) s \(Self.words(activity))", detail: activity.title)
    }

    /// Writes that the activity `id` failed with `error`; it ends as ever.
    package func failed(_ id: UUID, with error: any Error) {
        guard let activity = activities.first(where: { $0.id == id }) else { return }
        Self.log.error("An activity failed \(Self.words(activity))", error: error, context: activity.title)
    }

    /// Cancel: stops the activity `id` and takes it out of the corner at once.
    ///
    /// - Returns: The reply that tells it stopped; `nil` when it cannot be stopped or has ended.
    @discardableResult
    package func cancel(_ id: UUID) -> ActivityCancel? {
        guard let activity = activities.first(where: { $0.id == id }), let cancel = activity.cancel else { return nil }
        Self.log.notice("An activity was cancelled \(Self.words(activity))", detail: activity.title)
        end(id)
        cancel.run()
        return cancel
    }

    private static let log = DrakkarLog(.app)

    /// Where the activity runs and who started it, without the names of its title, which are user data.
    private static func words(_ activity: Activity) -> String {
        let machine = activity.machine == .thisMac ? "on this Mac" : "on a server"
        return "\(machine), started by \(activity.starter == .user ? "the user" : "Drakkar")"
    }
}

/// A begun activity: its source tells its progress and ends it through this, whatever became of the window that
/// started it.
@MainActor
package struct ActivityHandle {
    package private(set) weak var center: ActivityCenter?
    package let id: UUID

    /// Changes what the activity tells.
    package func update(_ change: (inout Activity) -> Void) {
        center?.update(id, change)
    }

    /// Ends the activity.
    package func end() {
        center?.end(id)
    }

    /// Writes that the activity failed with `error`; end it as ever.
    package func failed(with error: any Error) {
        center?.failed(id, with: error)
    }
}
