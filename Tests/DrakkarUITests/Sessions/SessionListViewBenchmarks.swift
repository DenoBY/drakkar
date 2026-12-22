import AppKit
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarModel
@testable import DrakkarState
@testable import DrakkarUI

/// Times the Sessions mode (⌘2) of a project with 2000 sessions: the first frame, the filled list, a
/// show again, and the list's part of one filter keystroke.
///
/// Run with `DRAKKAR_BENCH=1 swift test --filter SessionListViewBenchmarks`.
@MainActor
@Suite("Sessions benchmarks", .enabled(if: Bench.isOn))
struct SessionListViewBenchmarks {
    @Test("⌘2 on 2000 sessions")
    func sessionsMode() async throws {
        let project = try BenchProject(name: "shop")
        defer { project.remove() }
        try await project.fill(commits: 1, local: 0, remote: 0, tags: 0)
        try Self.write(2000, of: project)
        let host = FlippedView()
        let window = Bench.window(with: host, size: NSSize(width: 1200, height: 900))
        Bench.settle(window)

        // What SessionsMode's work area does as it comes on screen.
        let store = SessionsStore(project: project.store)
        var screen: SessionListScreen?
        let clock = ContinuousClock()
        let start = clock.now
        let made = SessionListScreen(store: store, project: project.store)
        screen = made
        host.addSubview(made)
        made.frame = host.bounds
        store.resume()
        Bench.settle(window)
        print("BENCH Sessions ⌘2 first frame, before the list: \(clock.now - start)")
        let deadline = clock.now + .seconds(120)
        while store.listed?.total != 2000, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        await Bench.drain()
        Bench.settle(window)
        print("BENCH Sessions ⌘2 until 2000 rows drawn, files read cold: \(clock.now - start)")
        #expect(store.listed?.total == 2000)

        await Bench.measure("Sessions ⌘2 again, 2000 sessions read", steps: 10) { _ in
            made.isHidden = true
            Bench.settle(window)
            made.isHidden = false
            await Bench.drain()
            Bench.settle(window)
        }

        let rows = try #require(store.listed?.rows)
        var listings: [SessionListing] = []
        for query in ["o", "or", "ord", "orde", "order", "order 1", "order 12", "order 1", "order", "o"] {
            var filter = SessionFilter()
            filter.text = query
            listings.append(await SessionListing.make(rows, filter: filter, now: Date(), calendar: .current))
        }
        let list = SessionListView(actions: Self.noActions)
        made.isHidden = true
        host.addSubview(list)
        list.frame = host.bounds
        list.show(listings[0].groups, selectedID: nil, renamingID: nil, query: "o")
        Bench.settle(window)
        Bench.measure("Sessions list show per filter keystroke, 2000 sessions", steps: 30) { index in
            let listing = listings[index % listings.count]
            list.show(listing.groups, selectedID: listing.rows.first?.id, renamingID: nil, query: "order")
            Bench.settle(window)
        }
        store.pause()
        screen = nil
        withExtendedLifetime((window, screen)) {}
    }

    private static let noActions = SessionRowActions(
        view: { _ in },
        goToTab: { _ in },
        continueSession: { _ in },
        fork: { _ in },
        beginRename: { _ in },
        rename: { _, _ in },
        cancelRename: {},
        select: { _ in },
        open: { _ in },
        toggleFavourite: { _ in },
        mainName: { "main" },
        renameNote: { "" }
    )

    /// Writes `count` two-message sessions of the project's root to the sandbox's `projects` folder.
    static func write(_ count: Int, of project: BenchProject) throws {
        var path = project.root.path(percentEncoded: false)
        if path.count > 1, path.hasSuffix("/") { path.removeLast() }
        let folder = project.homes.claude.projects.appending(
            path: ProjectFolderName.encode(path),
            directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for index in 0..<count {
            let id = UUID().uuidString.lowercased()
            let started = Date.now.addingTimeInterval(-Double(index) * 1800)
            let user: [String: Any] = [
                "type": "user", "uuid": "u-\(id)", "parentUuid": NSNull(), "sessionId": id,
                "timestamp": formatter.string(from: started), "cwd": path, "entrypoint": "cli",
                "gitBranch": index % 3 == 0 ? "main" : "feature/order-\(index % 40)",
                "message": ["role": "user", "content": "Fix the coupon total for order \(index); it is a cent off"],
            ]
            let assistant: [String: Any] = [
                "type": "assistant", "uuid": "a-\(id)", "parentUuid": "u-\(id)", "sessionId": id,
                "timestamp": formatter.string(from: started.addingTimeInterval(60)), "cwd": path,
                "gitBranch": "main",
                "message": [
                    "role": "assistant", "type": "message",
                    "content": [["type": "text", "text": "The total now rounds once, after the coupon."]],
                ],
            ]
            var file = Data()
            for record in [user, assistant] {
                file.append(try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]))
                file.append(Data("\n".utf8))
            }
            try file.write(to: folder.appending(path: "\(id).jsonl"))
        }
    }
}
