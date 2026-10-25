import Darwin
import Foundation

/// Tells which background commands of an agent run servers: a server never ends on its own, so the agent
/// does not wait for it.
package protocol ServerProbe: Sendable {
    /// Finds the commands of `commands` that run a server under process `pid`.
    ///
    /// - Parameters:
    ///   - commands: Shell commands the agent runs in the background, by task id.
    ///   - pid: The agent's process, which started them.
    /// - Returns: The ids of the commands whose process, or a process it started, listens on a TCP port.
    func servers(among commands: [String: String], under pid: Int32) async -> Set<String>
}

/// ``ServerProbe`` from the kernel (`proc_listchildpids`, `KERN_PROCARGS2`, `proc_pidfdinfo`): nothing
/// is launched, no file read.
///
/// A command runs in a topmost process under the agent's whose arguments hold its words in order. The
/// agent starts it in a shell whose `-c` script quotes it (Claude Code runs
/// `zsh -c "… eval '<command>' < /dev/null …"`), so arguments and command are compared without quotes
/// and backslashes, word by word. A process goes to one command: the longest commands take theirs first,
/// and of the processes that hold a command, the one with the fewest other words takes it, so `npm test`
/// does not take the shell of `npm test && npm run dev`.
package struct SystemServerProbe: ServerProbe {
    private let commandLines: any ProcessCommandLines

    package init(commandLines: any ProcessCommandLines = SystemProcessCommandLines()) {
        self.commandLines = commandLines
    }

    @concurrent
    package func servers(among commands: [String: String], under pid: Int32) async -> Set<String> {
        guard pid > 0, !commands.isEmpty else { return [] }
        var tree = ProcessTree(commandLines: commandLines)
        var claimed: Set<Int32> = []
        var found: Set<String> = []
        let wanted = commands.map { (id: $0.key, words: Self.words($0.value)) }.filter { !$0.words.isEmpty }
        // Longest first; by id among equals, so two tasks of one command take its processes the same way
        // every time.
        for (id, words) in wanted.sorted(by: { ($0.words.count, $1.id) > ($1.words.count, $0.id) }) {
            let runners = tree.runners(of: words, under: pid, skipping: claimed)
            guard let runner = runners.min(by: { tree.arguments(of: $0).count < tree.arguments(of: $1).count })
            else { continue }
            claimed.insert(runner)
            if tree.listens(under: runner) { found.insert(id) }
        }
        return found
    }

    /// `text` as the words compared, with a space before and after each: no quotes or backslashes, one
    /// space between words, composed characters.
    static func words(_ text: String) -> String {
        let bare = text.precomposedStringWithCanonicalMapping.filter { !"'\"\\".contains($0) }
        let words = bare.split(whereSeparator: \.isWhitespace)
        return words.isEmpty ? "" : " " + words.joined(separator: " ") + " "
    }
}

/// The processes under one process, read from the kernel as they are asked for.
private struct ProcessTree {
    let commandLines: any ProcessCommandLines
    private var children: [Int32: [Int32]] = [:]
    private var words: [Int32: String] = [:]
    private var listening: [Int32: Bool] = [:]

    init(commandLines: any ProcessCommandLines) {
        self.commandLines = commandLines
    }

    /// The topmost processes under `root` whose arguments hold `command`, both as
    /// ``SystemServerProbe/words(_:)``; `claimed`, processes other commands took, and what runs under them
    /// are left out.
    mutating func runners(of command: String, under root: Int32, skipping claimed: Set<Int32>) -> [Int32] {
        var found: [Int32] = []
        var queue = children(of: root)
        var seen = Set(queue)
        while !queue.isEmpty {
            let pid = queue.removeFirst()
            if claimed.contains(pid) { continue }
            if arguments(of: pid).contains(command) {
                found.append(pid)
                continue
            }
            for child in children(of: pid) where seen.insert(child).inserted { queue.append(child) }
        }
        return found
    }

    /// True when `root` or a process under it listens on a TCP port.
    mutating func listens(under root: Int32) -> Bool {
        var queue = [root]
        var seen: Set<Int32> = [root]
        while !queue.isEmpty {
            let pid = queue.removeFirst()
            if listens(pid) { return true }
            for child in children(of: pid) where seen.insert(child).inserted { queue.append(child) }
        }
        return false
    }

    private mutating func children(of pid: Int32) -> [Int32] {
        if let known = children[pid] { return known }
        let read = Self.readChildren(of: pid)
        children[pid] = read
        return read
    }

    /// The arguments of `pid` as ``SystemServerProbe/words(_:)``; empty when they cannot be read.
    mutating func arguments(of pid: Int32) -> String {
        if let known = words[pid] { return known }
        let read = commandLines.arguments(of: pid).map { SystemServerProbe.words($0.joined(separator: " ")) } ?? ""
        words[pid] = read
        return read
    }

    private mutating func listens(_ pid: Int32) -> Bool {
        if let known = listening[pid] { return known }
        let read = Self.readListens(pid)
        listening[pid] = read
        return read
    }

    private static func readChildren(of pid: Int32) -> [Int32] {
        var capacity = 32
        while true {
            var buffer = [pid_t](repeating: 0, count: capacity)
            let count = buffer.withUnsafeMutableBytes {
                proc_listchildpids(pid, $0.baseAddress, Int32($0.count))
            }
            guard count >= 0 else { return [] }
            // A full buffer may have cut the list short.
            if Int(count) < capacity { return buffer.prefix(Int(count)).filter { $0 > 0 } }
            capacity *= 2
        }
    }

    /// True when a socket of `pid` is a TCP one in the LISTEN state.
    private static func readListens(_ pid: Int32) -> Bool {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return false }
        let stride = MemoryLayout<proc_fdinfo>.stride
        // Room for descriptors opened since the size was read.
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / stride + 16)
        let read = descriptors.withUnsafeMutableBytes {
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
        }
        guard read > 0 else { return false }
        let infoSize = Int32(MemoryLayout<socket_fdinfo>.size)
        for descriptor in descriptors.prefix(Int(read) / stride)
        where descriptor.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            guard proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDSOCKETINFO, &info, infoSize) == infoSize else {
                continue
            }
            if info.psi.soi_kind == Int32(SOCKINFO_TCP), info.psi.soi_proto.pri_tcp.tcpsi_state == Int32(TSI_S_LISTEN) {
                return true
            }
        }
        return false
    }
}
