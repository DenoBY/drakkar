/// What the processes of a background command do at one moment.
package struct ShellActivity: Sendable, Hashable {
    /// True when its process, or a process it started, listens on a TCP port of its own, outside the system's
    /// range for temporary ports.
    package var listens: Bool
    /// The processor time its processes have used, with that of the processes they waited for.
    package var processorTime: Duration

    package init(listens: Bool, processorTime: Duration = .zero) {
        self.listens = listens
        self.processorTime = processorTime
    }
}

/// Tells what the background commands of an agent do, so the agent does not wait for a server: one never
/// ends on its own.
package protocol ServerProbe: Sendable {
    /// Reads what the commands of `commands` do under process `pid`.
    ///
    /// - Parameters:
    ///   - commands: Shell commands the agent runs in the background, by task id.
    ///   - pid: The agent's process, which started them.
    /// - Returns: What the processes of each command do, by task id; a command with no process under `pid`
    ///   is left out.
    func activity(of commands: [String: String], under pid: Int32) async -> [String: ShellActivity]
}

/// What a ``ServerProbe`` reads of the system's processes, one process at a time: each system's probe reads them
/// its own way, and ``ProcessTreeProbe`` makes the same of them on every system.
package protocol ProbedProcesses {
    /// The processes `pid` started that still run; none when it cannot be read.
    func children(of pid: Int32) -> [Int32]
    /// The arguments `pid` was started with; `nil` when they cannot be read.
    func arguments(of pid: Int32) -> [String]?
    /// The local ports of the TCP sockets of `pid` in the LISTEN state.
    func listeningPorts(of pid: Int32) -> [Int]
    /// The processor time of `pid` and of the children it waited for; zero when it cannot be read.
    func processorTime(of pid: Int32) -> Duration
    /// The value of the variable `name` in the environment `pid` was started with.
    func environmentValue(_ name: String, of pid: Int32) -> EnvironmentLookup
}

/// Finds the processes of an agent's background commands under its process and reads what they do: the rule every
/// system's ``ServerProbe`` goes by.
///
/// A command runs in a topmost process under the agent's whose arguments hold its words in order. The agent starts
/// it in a shell whose `-c` script quotes it (Claude Code runs `zsh -c "… eval '<command>' < /dev/null …"`), so
/// arguments and command are compared without quotes and backslashes, word by word, as canonically equivalent text.
/// A process goes to one command: the longest commands take theirs first, and of the processes that hold a command,
/// the one with the fewest other words takes it, so `npm test` does not take the shell of `npm test && npm run dev`.
///
/// A server listens on the port it was told (`npm run dev` on 5173, `php artisan serve` on 8000); tests and builds
/// that serve for a while bind port 0, and the system gives them one of its temporary ports. So only a listening
/// socket outside that range makes a server, or one on a port of the block of the agent's workspace (its
/// `DRAKKAR_PORT_BASE` and `DRAKKAR_PORT_COUNT`): Linux's temporary ports, 32768–60999 by default, hold every block.
package struct ProcessTreeProbe {
    private let processes: any ProbedProcesses
    /// Ports of sockets that serve for a while, not a server's.
    private let temporaryPorts: ClosedRange<Int>
    /// The ports of the agent's workspace, a server's wherever they are.
    private var ownPorts: ClosedRange<Int>?
    private var children: [Int32: [Int32]] = [:]
    private var words: [Int32: [String]] = [:]
    private var listening: [Int32: Bool] = [:]

    package init(processes: any ProbedProcesses, temporaryPorts: ClosedRange<Int>) {
        self.processes = processes
        self.temporaryPorts = temporaryPorts
    }

    /// Reads what the commands of `commands` do under process `pid`, as ``ServerProbe/activity(of:under:)``.
    package mutating func activity(of commands: [String: String], under pid: Int32) -> [String: ShellActivity] {
        guard pid > 0, !commands.isEmpty else { return [:] }
        let block = Self.portBlock(of: pid, in: processes)
        if block != ownPorts { listening = [:] }
        ownPorts = block
        var claimed: Set<Int32> = []
        var found: [String: ShellActivity] = [:]
        let wanted = commands.map { (id: $0.key, words: Self.words($0.value)) }.filter { !$0.words.isEmpty }
        // Longest first; by id among equals, so two tasks of one command take its processes the same way
        // every time.
        for (id, words) in wanted.sorted(by: { ($0.words.count, $1.id) > ($1.words.count, $0.id) }) {
            let runners = runners(of: words, under: pid, skipping: claimed)
            guard let runner = runners.min(by: { arguments(of: $0).count < arguments(of: $1).count }) else { continue }
            claimed.insert(runner)
            found[id] = ShellActivity(listens: listens(under: runner), processorTime: processorTime(under: runner))
        }
        return found
    }

    /// `text` as the words compared: no quotes or backslashes, split at white space.
    package static func words(_ text: String) -> [String] {
        text.filter { !"'\"\\".contains($0) }.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// True when the words of `command` come in `arguments` in order, one after another.
    ///
    /// Words compare as canonically equivalent text, as Swift's strings do.
    package static func holds(_ arguments: [String], _ command: [String]) -> Bool {
        guard !command.isEmpty, command.count <= arguments.count else { return false }
        return (0...(arguments.count - command.count)).contains { start in
            command.indices.allSatisfy { arguments[start + $0] == command[$0] }
        }
    }

    /// The topmost processes under `root` whose arguments hold `command`; `claimed`, processes other commands took,
    /// and what runs under them are left out.
    private mutating func runners(of command: [String], under root: Int32, skipping claimed: Set<Int32>) -> [Int32] {
        var found: [Int32] = []
        var queue = children(of: root)
        var seen = Set(queue)
        while !queue.isEmpty {
            let pid = queue.removeFirst()
            if claimed.contains(pid) { continue }
            if Self.holds(arguments(of: pid), command) {
                found.append(pid)
                continue
            }
            for child in children(of: pid) where seen.insert(child).inserted { queue.append(child) }
        }
        return found
    }

    /// True when `root` or a process under it listens on a TCP port outside ``temporaryPorts``.
    private mutating func listens(under root: Int32) -> Bool {
        var queue = [root]
        var seen: Set<Int32> = [root]
        while !queue.isEmpty {
            let pid = queue.removeFirst()
            if listens(pid) { return true }
            for child in children(of: pid) where seen.insert(child).inserted { queue.append(child) }
        }
        return false
    }

    /// The processor time `root` and the processes under it have used, with that of the processes they waited for:
    /// it only grows while they run.
    private mutating func processorTime(under root: Int32) -> Duration {
        var queue = [root]
        var seen: Set<Int32> = [root]
        var total = Duration.zero
        while !queue.isEmpty {
            let pid = queue.removeFirst()
            total += processes.processorTime(of: pid)
            for child in children(of: pid) where seen.insert(child).inserted { queue.append(child) }
        }
        return total
    }

    private mutating func children(of pid: Int32) -> [Int32] {
        if let known = children[pid] { return known }
        let read = processes.children(of: pid)
        children[pid] = read
        return read
    }

    /// The arguments of `pid` as ``words(_:)``; none when they cannot be read.
    private mutating func arguments(of pid: Int32) -> [String] {
        if let known = words[pid] { return known }
        let read = processes.arguments(of: pid).map { Self.words($0.joined(separator: " ")) } ?? []
        words[pid] = read
        return read
    }

    private mutating func listens(_ pid: Int32) -> Bool {
        if let known = listening[pid] { return known }
        let read = processes.listeningPorts(of: pid).contains {
            !temporaryPorts.contains($0) || ownPorts?.contains($0) == true
        }
        listening[pid] = read
        return read
    }

    /// The workspace's block of ports in the environment of `pid`; `nil` without one.
    private static func portBlock(of pid: Int32, in processes: any ProbedProcesses) -> ClosedRange<Int>? {
        func number(_ name: String) -> Int? {
            guard case .value(let text) = processes.environmentValue(name, of: pid) else { return nil }
            return Int(text)
        }
        guard let base = number(WorkspaceEnvironment.portBase), let count = number(WorkspaceEnvironment.portCount),
            base > 0, count > 0, base <= 65535 - count + 1
        else { return nil }
        return base...(base + count - 1)
    }
}
