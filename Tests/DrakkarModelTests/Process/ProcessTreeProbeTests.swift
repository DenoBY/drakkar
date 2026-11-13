import DrakkarModel
import Testing

/// Which processes under an agent run its background commands, and which of them serve, on a made-up process tree.
struct ProcessTreeProbeTests {
    /// A process tree with the arguments, listening ports and processor times of its processes.
    struct Tree: ProbedProcesses {
        var parents: [Int32: Int32] = [:]
        var arguments: [Int32: [String]] = [:]
        var ports: [Int32: [Int]] = [:]
        var times: [Int32: Duration] = [:]
        var environments: [Int32: [String: String]] = [:]

        /// Adds process `pid` under `parent`.
        mutating func add(_ pid: Int32, under parent: Int32, _ arguments: [String], ports: [Int] = []) {
            parents[pid] = parent
            self.arguments[pid] = arguments
            self.ports[pid] = ports
        }

        func children(of pid: Int32) -> [Int32] {
            parents.filter { $0.value == pid }.map(\.key).sorted()
        }

        func arguments(of pid: Int32) -> [String]? {
            arguments[pid]
        }

        func listeningPorts(of pid: Int32) -> [Int] {
            ports[pid] ?? []
        }

        func processorTime(of pid: Int32) -> Duration {
            times[pid] ?? .zero
        }

        func environmentValue(_ name: String, of pid: Int32) -> EnvironmentLookup {
            guard let environment = environments[pid] else { return .unreadable }
            return environment[name].map { .value($0) } ?? .unset
        }
    }

    /// Claude Code's shell around a background command.
    static func shell(_ command: String) -> [String] {
        ["/bin/zsh", "-c", "eval '\(command.replacing("'", with: #"'"'"'"#))' < /dev/null && pwd -P >| /tmp/cwd"]
    }

    static let agent: Int32 = 100

    static func activity(_ tree: Tree, _ commands: [String: String]) -> [String: ShellActivity] {
        var probe = ProcessTreeProbe(processes: tree, temporaryPorts: 32768...60999)
        return probe.activity(of: commands, under: agent)
    }

    @Test("A command whose process, or one under it, listens on a port of its own serves; a quiet one does not")
    func findsServers() {
        var tree = Tree()
        tree.add(200, under: Self.agent, Self.shell("npm run dev"))
        tree.add(201, under: 200, ["node", "vite"], ports: [5173])
        tree.add(300, under: Self.agent, Self.shell("sleep 60; echo 'done'"))
        tree.add(301, under: 300, ["sleep", "60"])
        tree.times = [200: .milliseconds(10), 201: .milliseconds(500), 300: .milliseconds(1)]

        let found = Self.activity(tree, ["srv": "npm run dev", "slp": "sleep 60; echo 'done'", "gone": "make lint"])
        #expect(
            found == [
                "srv": ShellActivity(listens: true, processorTime: .milliseconds(510)),
                "slp": ShellActivity(listens: false, processorTime: .milliseconds(1)),
            ]
        )
    }

    @Test("A port of the system's temporary ones is no server's; one beside it, outside them, is")
    func temporaryPorts() {
        var tree = Tree()
        tree.add(200, under: Self.agent, Self.shell("npm test"), ports: [41234])
        tree.add(300, under: Self.agent, Self.shell("php artisan serve"), ports: [41235, 8000])
        let found = Self.activity(tree, ["tests": "npm test", "serve": "php artisan serve"])
        #expect(found["tests"]?.listens == false)
        #expect(found["serve"]?.listens == true)
    }

    @Test("A port of the agent's workspace block serves though the system's temporary ports hold it, as on Linux")
    func workspacePortsServe() {
        var tree = Tree()
        tree.add(200, under: Self.agent, Self.shell("npm run dev"), ports: [41232])
        tree.add(300, under: Self.agent, Self.shell("npm test"), ports: [41300])
        let commands = ["dev": "npm run dev", "tests": "npm test"]
        tree.environments[Self.agent] = ["DRAKKAR_PORT_BASE": "41230", "DRAKKAR_PORT_COUNT": "10"]
        let found = Self.activity(tree, commands)
        #expect(found["dev"]?.listens == true)
        // Another workspace's block, or a temporary port: not this agent's server.
        #expect(found["tests"]?.listens == false)

        for environment in [
            [:], ["DRAKKAR_PORT_BASE": "41230"], ["DRAKKAR_PORT_BASE": "x", "DRAKKAR_PORT_COUNT": "10"],
        ] {
            tree.environments[Self.agent] = environment
            #expect(Self.activity(tree, commands)["dev"]?.listens == false, "\(environment)")
        }
    }

    @Test("A command does not take the shell of a longer one that holds it; alone, it takes its own")
    func takesClosestProcess() {
        var tree = Tree()
        tree.add(200, under: Self.agent, Self.shell("sleep 61 & npm run dev"), ports: [5173])
        tree.add(300, under: Self.agent, Self.shell("sleep 61"))
        let both = Self.activity(tree, ["tests": "sleep 61", "both": "sleep 61 & npm run dev"])
        #expect(both["tests"]?.listens == false)
        #expect(both["both"]?.listens == true)
        // The shell with the fewest other words, though the longer one comes first.
        #expect(Self.activity(tree, ["tests": "sleep 61"])["tests"]?.listens == false)
    }

    @Test("Only processes under the agent's run its commands, and the topmost that holds a command runs it")
    func underTheAgentOnly() {
        var tree = Tree()
        tree.add(200, under: 1, Self.shell("npm run dev"), ports: [5173])
        tree.add(300, under: Self.agent, Self.shell("make serve"))
        tree.add(301, under: 300, ["make", "serve"], ports: [8080])
        let found = Self.activity(tree, ["srv": "npm run dev", "make": "make serve"])
        #expect(found.keys.sorted() == ["make"])
        // The shell runs it, its child that holds the words too is under it: the port is the command's.
        #expect(found["make"]?.listens == true)
        #expect(Self.activity(tree, ["srv": "npm run dev"]).isEmpty)
    }

    @Test("Words compare without quotes and backslashes, whole words only, as canonically equivalent text")
    func words() {
        let wrapper =
            #"source /Users/me/.claude/shell-snapshots/snapshot-zsh.sh 2>/dev/null || true && eval 'sleep 120; echo '"'"'it'"'"''"'"'s done'"'"'' < /dev/null && pwd -P >| /tmp/claude-4726-cwd"#
        let arguments = ProcessTreeProbe.words(wrapper)
        #expect(ProcessTreeProbe.holds(arguments, ProcessTreeProbe.words("sleep 120; echo 'it''s done'")))
        #expect(ProcessTreeProbe.holds(arguments, ProcessTreeProbe.words("sleep  120;\necho its done")))
        #expect(!ProcessTreeProbe.holds(arguments, ProcessTreeProbe.words("leep 120")))
        #expect(!ProcessTreeProbe.holds(arguments, ProcessTreeProbe.words("sleep 12")))
        #expect(!ProcessTreeProbe.holds(arguments, ProcessTreeProbe.words("echo sleep")))
        #expect(ProcessTreeProbe.words(" \n ").isEmpty)
        #expect(!ProcessTreeProbe.holds(arguments, []))
        // Composed and decomposed é.
        #expect(ProcessTreeProbe.holds(["open", "caf\u{E9}.txt"], ProcessTreeProbe.words("open cafe\u{301}.txt")))
    }
}
