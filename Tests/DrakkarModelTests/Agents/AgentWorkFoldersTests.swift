import Foundation
import Testing

@testable import DrakkarModel

@Suite("The folders an agent and its subagents work in")
struct AgentWorkFoldersTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let copy = "/p/app-5"

    private static func works(_ turn: AgentTurn, in copy: String = Self.copy, outside nested: [String] = []) -> Bool {
        let folder = URL(filePath: copy, directoryHint: .isDirectory)
        return turn.workFolders.work(in: folder, outside: nested)
    }

    private static func event(_ kind: AgentEvent.Kind, by subagent: String? = nil, in folders: [String]? = nil)
        -> AgentEvent
    {
        AgentEvent(
            agent: .impliedAgent,
            paneID: "p1",
            sessionID: "s1",
            subagentID: subagent,
            receivedAt: now,
            workFolders: folders,
            kind: kind
        )
    }

    private static func turn(_ events: [AgentEvent], from turn: AgentTurn = AgentTurn()) -> AgentTurn {
        var turn = turn
        for event in events { turn.apply(event, ask: nil, limitResetsAt: nil, now: now) }
        return turn
    }

    private static let prompt = event(.promptSubmitted(by: .user, title: nil))

    private static func work(_ folder: String, by subagent: String? = nil) -> AgentEvent {
        event(.working(activity: nil), by: subagent, in: [folder])
    }

    private static func stop(_ work: BackgroundWork?) -> AgentEvent { event(.turnEnded(lastMessage: nil, work: work)) }

    private static func stop(of subagent: String, _ work: BackgroundWork) -> AgentEvent {
        event(.subagentEnded(work: work, maybeInCopy: false), by: subagent)
    }

    @Test func aSubagentWorksInACopyUntilItStops() {
        let started = Self.turn([
            Self.prompt, Self.event(.subagentStarted, by: "a1"), Self.work("/p/app-5/Sources", by: "a1"),
            Self.stop(BackgroundWork(agents: ["a1"])),
        ])
        #expect(Self.works(started))
        #expect(!Self.works(started, in: "/p/app-52") && !Self.works(started, in: "/p/app"))
        #expect(!Self.works(started, outside: ["Sources"]))

        let task = BackgroundWork(tasks: ["t1": RunningTask(kind: .shell, owner: "a1")])
        let paused = Self.turn([Self.stop(of: "a1", task)], from: started)
        #expect(Self.works(paused))
        #expect(Self.works(Self.turn([Self.prompt], from: paused)))

        let stopped = Self.turn([Self.stop(of: "a1", BackgroundWork())], from: paused)
        #expect(!Self.works(stopped))
        let late = Self.turn([Self.work(Self.copy, by: "a1")], from: stopped)
        #expect(!Self.works(late))
        let again = Self.turn([Self.event(.subagentStarted, by: "a1"), Self.work(Self.copy, by: "a1")], from: late)
        #expect(Self.works(again))
        #expect(!Self.works(Self.turn([Self.stop(BackgroundWork())], from: again)))
    }

    @Test func theAgentItselfWorksInACopyUntilItsTurnEnds() {
        let working = Self.turn([Self.prompt, Self.work(Self.copy), Self.work("/p/app")])
        #expect(Self.works(working))
        let ends: [AgentEvent.Kind] = [
            .turnEnded(lastMessage: nil, work: nil), .sessionEnded(reason: .exit),
            .turnFailed(error: nil, details: nil, lastMessage: nil, work: nil),
            .limitReached(lastMessage: nil, work: nil), .promptSubmitted(by: .user, title: nil),
        ]
        for end in ends.map({ Self.event($0) }) {
            #expect(!Self.works(Self.turn([end], from: working)))
        }
        for fact in [AgentTurnFact.exited(code: 0), .retired, .shellLeft, .launched(withPrompt: false, session: nil)] {
            var turn = working
            turn.take(fact, now: Self.now)
            #expect(!Self.works(turn))
        }
    }

    @Test func aSubagentTakesACopyOverFromTheAgentThatHandedItOut() {
        let other = "/p/app-6"
        let handedOut = Self.turn([Self.prompt, Self.work(Self.copy), Self.work(other)])
        let taken = Self.turn(
            [Self.event(.subagentStarted, by: "a1"), Self.work("/p/app-5/Sources", by: "a1")],
            from: handedOut
        )
        #expect(Self.works(taken) && Self.works(taken, in: other))
        let left = Self.turn([Self.stop(of: "a1", BackgroundWork())], from: taken)
        #expect(!Self.works(left) && Self.works(left, in: other))
        #expect(Self.works(Self.turn([Self.work("/p/app-5/Tests")], from: left)))
    }

    @Test func escEndsTheWorkOfTheAgentAndOfTheSubagentsItWaitedFor() {
        var turn = Self.turn([
            Self.prompt, Self.work("/p/own"), Self.event(.subagentStarted, by: "near"),
            Self.event(.subagentStarted, by: "far"),
            Self.event(.helperLaunched(HelperLaunch(subagent: "far", run: .background))),
            Self.work("/p/near", by: "near"), Self.work("/p/far", by: "far"),
        ])
        for copy in ["/p/own", "/p/near", "/p/far"] { #expect(Self.works(turn, in: copy), "\(copy)") }
        let idle = AgentPresence(
            pid: 1,
            sessionID: "s1",
            status: .idle,
            statusUpdatedAt: Self.now.addingTimeInterval(1)
        )
        turn.take(.registry(idle, settle: UUID()), now: Self.now)
        #expect(!Self.works(turn, in: "/p/own") && !Self.works(turn, in: "/p/near") && Self.works(turn, in: "/p/far"))
    }

    @Test(arguments: [
        ("git worktree add -b fix ../app-5 develop", ["/p/app-5"]),
        ("git -C /p/app-5 commit -qm \"$(cat <<'EOF'\ncd /p/other\nEOF\n)\"", ["/p/app-5"]),
        ("cd /p/app-5 && swift build 2>&1 | tail -5", ["/p/app-5"]),
        ("cd /p/app-5", ["/p/app-5"]),
        ("cd ../app-5; git status --short; git commit -am x", ["/p/app-5"]),
        ("cat > /p/app-5/Sources/a.swift <<'EOF'\nlet a = 1\nEOF", ["/p/app-5/Sources"]),
        ("sed -i '' s/a/b/ x.swift", ["/p/app"]),
        ("cd /private/tmp/app-5 && make > /dev/null", ["/tmp/app-5"]),
        ("find . -name '*.swift' | xargs sed -i '' s/a/b/", ["/p/app"]),
        ("git ls-files | xargs -n 1 git -C /p/app-5 add", ["/p/app-5"]),
        ("timeout 60 git -C /p/app-5 commit -am x", ["/p/app-5"]),
        ("if [[ -f /p/app-5/a ]]; then cd /p/app-5 && { make; }; fi", ["/p/app-5"]),
        ("pushd /p/app-5 && ls; popd; make", ["/p/app"]),
        ("cd /p/app-5 && git diff | tr a b | less; comm a b | column -t; shasum a", []),
        ("cd /p/app-5 && find . -name '*.md' | xargs grep -n add | xargs", []),
        ("cd /p/app-5 && while read -r x; do echo $x; done < list; set -e; ps ax; lsof -i; gh pr view", []),
        ("cd /p/app-5 && [[ -f a || -f b && -d c ]] && { cat a; }", []),
        ("cd /p/app-5 && nice -n 5 cat a; env A=1 wc -l a; timeout -k 5 60 git log; command -v make", []),
        ("pushd /p/app-5 && ls && popd", []),
        ("cd /p/app-5 && [[ -f a ]]", []),
        ("git -C /p/app-5 status && git -C /p/app-5 log -3", []),
        ("cd /p/app-5 && git diff | head; ls; grep -rn add . 2>/dev/null", []),
        ("for d in /p/app-5 /p/app-6; do git -C $d status; done", []),
        ("cat /p/app-5/README.md; ls /p/app-5", []),
        ("git worktree list; git worktree remove /p/app-5", []),
        ("cd $COPY && git commit -am x", []),
        ("echo 'cd /p/app-5 && make'", []),
    ])
    func whatACommandWorksIn(command: String, folders: [String]) {
        let cwd = URL(filePath: "/p/app", directoryHint: .isDirectory)
        #expect(CommandFolders.worked(by: command, in: cwd) == folders)
    }
}
