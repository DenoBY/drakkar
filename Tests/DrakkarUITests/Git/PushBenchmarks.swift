import AppKit
import DrakkarCore
import DrakkarServices
import Foundation
import QuartzCore
import Synchronization
import Testing

@testable import DrakkarState
@testable import DrakkarUI

/// Times Push… on a branch 240 commits and 752 files ahead of its upstream: reading git, the first show, a
/// step through the commits, All changes, Collapse all and Expand all, and scrolling the files.
///
/// Run with `DRAKKAR_BENCH=1 swift test --no-parallel --filter PushBenchmarks`; `DRAKKAR_BENCH_REPO=<folder>`
/// measures a repository of yours with an upstream instead of the one made here.
@MainActor
@Suite("Push benchmarks", .enabled(if: Bench.isOn))
struct PushBenchmarks {
    private static let commits = 240
    private static let files = 752

    @Test("Push of 240 commits and 752 files")
    func push() async throws {
        let runner = TimedRunner()
        let existing = ProcessInfo.processInfo.environment["DRAKKAR_BENCH_REPO"].map { URL(filePath: $0) }
        let project = try BenchProject(name: "shop", existing: existing, runner: runner)
        defer { project.remove() }
        if existing == nil { try Self.fill(project) }
        project.store.repository = .git(hasCommits: true)

        let store = PushStore(project: project.store, details: project.git)
        runner.reset()
        let clock = ContinuousClock()
        let loadStart = clock.now
        await store.load()
        print("BENCH Push load: \(clock.now - loadStart); \(runner.summary)")
        try #require(store.error == nil)
        print("BENCH Push has \(store.outgoing.count) commits, \(store.totals.count) files")

        let host = FlippedView()
        let window = Bench.window(with: host, size: NSSize(width: 1440, height: 900))
        var shown: (dialog: DialogView, focus: NSView)?
        await Bench.once("Push first show, built") {
            shown = PushDialogs.push(store: store, onPush: {}, onCancel: {})
        }
        let (dialog, focus) = try #require(shown)
        await Bench.once("Push first show, laid out and drawn") {
            dialog.show(in: window)
            Bench.settle(window)
        }
        let tree = try #require(Self.first(ChangedFilesTree.self, in: dialog))
        print("BENCH Push views: \(Self.count(dialog)) in the dialog, \(Self.count(tree)) in the tree")

        await Bench.measure("Push ↓ to a commit, until its files show", steps: 30) { _ in
            runner.reset()
            store.step(by: 1)
            await Bench.drain()
            Bench.settle(window)
            _ = await Self.eventually { store.selectedCommits.allSatisfy { store.files[$0.hash] != nil } }
            await Bench.drain()
            Bench.settle(window)
        }
        print("BENCH Push ↓ git of the last step: \(runner.summary); tree views \(Self.count(tree))")
        await Bench.measure("Push ↓ to a commit read before", steps: 30) { index in
            store.step(by: index < 15 ? -1 : 1)
            await Bench.drain()
            Bench.settle(window)
        }
        await Bench.measure("Push All changes and back to a commit", steps: 20) { index in
            if index.isMultiple(of: 2) { store.selectAllChanges() } else { store.step(by: 1) }
            await Bench.drain()
            Bench.settle(window)
        }
        store.selectAllChanges()
        await Bench.drain()
        Bench.settle(window)
        print("BENCH Push All changes tree views: \(Self.count(tree))")
        Bench.measure("Push Collapse all, then Expand all", steps: 20) { index in
            if index.isMultiple(of: 2) { tree.collapseAll() } else { tree.expandAll() }
            Bench.settle(window)
        }
        let fileScroll = try #require(tree.enclosingScrollView)
        Bench.measure("Push files scroll by 40 points", steps: 100) { index in
            let clip = fileScroll.contentView
            clip.scroll(to: NSPoint(x: 0, y: CGFloat(index % 50) * 40))
            fileScroll.reflectScrolledClipView(clip)
            Bench.settle(window)
        }
        let commitScroll = try #require(focus.enclosingScrollView)
        Bench.measure("Push commits scroll by 40 points", steps: 100) { index in
            let clip = commitScroll.contentView
            clip.scroll(to: NSPoint(x: 0, y: CGFloat(index % 50) * 40))
            commitScroll.reflectScrolledClipView(clip)
            Bench.settle(window)
        }
        withExtendedLifetime((window, dialog)) {}
    }

    /// A pushed commit on main and `commits` commits after it that change `files` files in nested folders.
    private static func fill(_ project: BenchProject) throws {
        try project.run(["init", "-q", "-b", "main"])
        var stream = ""
        let start = 1_700_000_000
        func commit(_ mark: Int, ref: String, message: String, changes: [String]) {
            stream += "commit \(ref)\nmark :\(mark)\n"
            stream += "committer Dev <dev@example.com> \(start + mark * 600) +0000\n"
            stream += "data \(message.utf8.count)\n\(message)"
            if mark > 1 { stream += "from :\(mark - 1)\n" }
            for path in changes {
                let content = (0..<(path.count % 40 + 5)).map { "line \($0) of \(path) at \(mark)\n" }.joined()
                stream += "M 644 inline \(path)\ndata \(content.utf8.count)\n\(content)\n"
            }
        }
        commit(1, ref: "refs/heads/main", message: "Start\n", changes: ["README.md"])
        stream += "reset refs/remotes/origin/main\nfrom :1\n\n"
        let paths = (0..<files).map { index in
            "Sources/Module\(index % 6)/Area\(index % 23)/Part\(index % 5)/File\(index).swift"
        }
        let share = files / commits + 1
        for index in 0..<commits {
            let own = (index * share..<min(files, (index + 1) * share)).map { paths[$0] }
            let again = index > 10 ? [paths[index * 7 % files], paths[index * 13 % files]] : []
            commit(index + 2, ref: "refs/heads/main", message: "Change \(index)\n", changes: own + again)
        }
        try project.run(["fast-import", "--quiet"], input: Data(stream.utf8))
        try project.run(["reset", "-q", "--hard", "main"])
        try project.run(["remote", "add", "origin", "https://example.invalid/shop.git"])
        try project.run(["config", "branch.main.remote", "origin"])
        try project.run(["config", "branch.main.merge", "refs/heads/main"])
    }

    private static func eventually(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(30)
        while !condition() {
            if ContinuousClock.now > deadline { return false }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return true
    }

    private static func count(_ view: NSView) -> Int {
        view.subviews.reduce(1) { $0 + count($1) }
    }

    private static func first<View: NSView>(_ type: View.Type, in view: NSView) -> View? {
        if let found = view as? View { return found }
        return view.subviews.lazy.compactMap { first(type, in: $0) }.first
    }
}

/// The system runner that counts and times the processes it runs, by git subcommand.
private nonisolated final class TimedRunner: ProcessRunner {
    private let inner = SystemProcessRunner()
    private let seen = Mutex<[String: (count: Int, time: Duration)]>([:])

    func run(_ request: ProcessRequest) async throws -> ProcessResult {
        let start = ContinuousClock.now
        defer {
            let spent = ContinuousClock.now - start
            seen.withLock { seen in
                let old = seen[Self.name(request)] ?? (0, .zero)
                seen[Self.name(request)] = (old.count + 1, old.time + spent)
            }
        }
        return try await inner.run(request)
    }

    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        inner.stream(request)
    }

    func reset() {
        seen.withLock { $0 = [:] }
    }

    var summary: String {
        let all = seen.withLock { $0 }
        let total = all.values.reduce(0) { $0 + $1.count }
        return "\(total) processes: "
            + all.sorted { $0.value.time > $1.value.time }
            .map { "\($0.key) ×\($0.value.count) \(Milliseconds.text($0.value.time))" }.joined(separator: ", ")
    }

    private static func name(_ request: ProcessRequest) -> String {
        var arguments = request.arguments[...]
        while let first = arguments.first, first.hasPrefix("-") {
            arguments = arguments.dropFirst(first == "-c" || first == "-C" ? 2 : 1)
        }
        return arguments.first ?? URL(filePath: request.executable).lastPathComponent
    }
}

private nonisolated enum Milliseconds {
    static func text(_ duration: Duration) -> String {
        let (seconds, attoseconds) = duration.components
        return String(format: "%.1f ms", Double(seconds) * 1000 + Double(attoseconds) / 1e15)
    }
}
