import Darwin
import DrakkarServices
import Foundation
import Synchronization

/// CPU time of the calling thread, of this process and of its reaped child processes.
nonisolated enum CPUClock {
    /// User and system time of the calling thread so far.
    static func thread() -> Duration {
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
        let port = mach_thread_self()
        defer { mach_port_deallocate(mach_task_self_, port) }
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                thread_info(port, thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return .zero }
        return duration(info.user_time) + duration(info.system_time)
    }

    /// User and system time of every thread of this process so far.
    static func process() -> Duration {
        usage(RUSAGE_SELF)
    }

    /// User and system time of the child processes that ended and were waited for so far.
    static func children() -> Duration {
        usage(RUSAGE_CHILDREN)
    }

    private static func usage(_ who: Int32) -> Duration {
        var usage = rusage()
        getrusage(who, &usage)
        return duration(usage.ru_utime) + duration(usage.ru_stime)
    }

    private static func duration(_ time: time_value_t) -> Duration {
        .seconds(Int64(time.seconds)) + .microseconds(Int64(time.microseconds))
    }

    private static func duration(_ time: timeval) -> Duration {
        .seconds(Int64(time.tv_sec)) + .microseconds(Int64(time.tv_usec))
    }
}

/// Measures the longest time the main thread was busy while the probe ran: a block posted to the main
/// queue every 2 ms reports how late it ran.
nonisolated final class MainStallProbe: Sendable {
    private let worst = Mutex(Duration.zero)
    private let running = Mutex(true)
    private let queue = DispatchQueue(label: "bench.main-stall-probe")

    init() {
        queue.async { self.tick() }
    }

    private func tick() {
        guard running.withLock({ $0 }) else { return }
        let posted = ContinuousClock.now
        DispatchQueue.main.async {
            let lateness = ContinuousClock.now - posted
            self.worst.withLock { $0 = max($0, lateness) }
            self.queue.asyncAfter(deadline: .now() + .milliseconds(2)) { self.tick() }
        }
    }

    /// Stops the probe and returns the longest delay seen.
    func stop() -> Duration {
        running.withLock { $0 = false }
        return worst.withLock { $0 }
    }
}

/// What one measured stretch cost: wall time, CPU of the main thread, of the whole process and of its
/// child processes, and the longest main-thread stall.
@MainActor
struct LoadSample {
    var wall: Duration
    var mainCPU: Duration
    var processCPU: Duration
    var childrenCPU: Duration
    var worstStall: Duration

    /// Measures `work`, run on the main actor.
    static func measure(_ work: () async -> Void) async -> LoadSample {
        let probe = MainStallProbe()
        let clock = ContinuousClock()
        let main = CPUClock.thread()
        let process = CPUClock.process()
        let children = CPUClock.children()
        let start = clock.now
        await work()
        let wall = clock.now - start
        return LoadSample(
            wall: wall,
            mainCPU: CPUClock.thread() - main,
            processCPU: CPUClock.process() - process,
            childrenCPU: CPUClock.children() - children,
            worstStall: probe.stop()
        )
    }

    var line: String {
        "wall \(Self.ms(wall)), main thread CPU \(Self.ms(mainCPU)), process CPU \(Self.ms(processCPU)), "
            + "child processes CPU \(Self.ms(childrenCPU)), worst main stall \(Self.ms(worstStall))"
    }

    nonisolated static func ms(_ duration: Duration) -> String {
        let (seconds, attoseconds) = duration.components
        let value = Double(seconds) * 1000 + Double(attoseconds) / 1e15
        return String(format: "%.1f ms", value)
    }
}

/// The system runner that counts the processes it starts, by command, and tells when none ran for a while.
nonisolated final class CountingRunner: ProcessRunner {
    private let inner: SystemProcessRunner
    private let commands = Mutex<[String: Int]>([:])
    private let times = Mutex<[String: Duration]>([:])
    private let inFlight = Mutex(0)
    private let lastEnd = Mutex(ContinuousClock.now)

    init(environment: [String: String]) {
        inner = SystemProcessRunner(environment: environment)
    }

    func run(_ request: ProcessRequest) async throws -> ProcessResult {
        note(request)
        inFlight.withLock { $0 += 1 }
        let start = ContinuousClock.now
        defer {
            let name = Self.command(of: request)
            times.withLock { $0[name, default: .zero] += ContinuousClock.now - start }
            inFlight.withLock { $0 -= 1 }
            lastEnd.withLock { $0 = .now }
        }
        return try await inner.run(request)
    }

    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        note(request)
        lastEnd.withLock { $0 = .now }
        return inner.stream(request)
    }

    private func note(_ request: ProcessRequest) {
        let name = Self.command(of: request)
        commands.withLock { $0[name, default: 0] += 1 }
    }

    /// `git status`, `git rev-list --count`: the program and its subcommand, with git's `-c` options left out.
    private static func command(of request: ProcessRequest) -> String {
        let program = URL(filePath: request.executable).lastPathComponent
        var arguments = request.arguments[...]
        while let first = arguments.first, first.hasPrefix("-") {
            arguments = arguments.dropFirst(first == "-c" || first == "-C" ? 2 : 1)
        }
        guard let subcommand = arguments.first else { return program }
        let option = arguments.dropFirst().first { $0.hasPrefix("--") && !$0.contains("=") }
        let shown = subcommand == "rev-list" || subcommand == "diff" ? [subcommand, option ?? ""] : [subcommand]
        return ([program] + shown).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    /// Forgets the counts so far.
    func reset() {
        commands.withLock { $0 = [:] }
        times.withLock { $0 = [:] }
    }

    /// The processes started since the last reset, by command.
    var counts: [String: Int] {
        commands.withLock { $0 }
    }

    var total: Int {
        counts.values.reduce(0, +)
    }

    /// The counts as one line, most frequent first.
    var summary: String {
        let spent = times.withLock { $0 }
        let parts = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .map { "\($0.key) ×\($0.value) \(LoadSample.ms(spent[$0.key] ?? .zero))" }
        return "\(total) processes: " + parts.joined(separator: ", ")
    }

    /// Waits until no process has run for `quiet`, at most `limit`.
    func settle(quiet: Duration = .milliseconds(400), limit: Duration = .seconds(120)) async {
        let deadline = ContinuousClock.now + limit
        while ContinuousClock.now < deadline {
            let idle = inFlight.withLock { $0 } == 0 && ContinuousClock.now - lastEnd.withLock { $0 } > quiet
            if idle { return }
            try? await Task.sleep(for: .milliseconds(25))
        }
    }
}
