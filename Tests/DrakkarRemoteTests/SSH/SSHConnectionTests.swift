import Darwin
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarRemote

/// `SSHConnection` with an ssh of the test's own: a shell script that plays `ssh -G`, `ssh -O`, a master and a
/// channel, each made slow or failing by a file in its folder.
@Suite(.hangGuard)
struct SSHConnectionTests {
    let folder: ShortDirectory
    let askpass: AskpassServer
    let target: SSHTarget
    var options = SSHOptions()

    init() throws {
        folder = try ShortDirectory()
        askpass = try AskpassServer.start(in: folder.directory)
        target = try SSHTarget(host: "box")
        options.executable = folder.directory.file("ssh")
        // Long enough for a script to start on a busy machine; a run that hangs costs it whole.
        options.shortRunLimit = .seconds(3)
        // The master writes its pid to `master`, and each start to `masters`; `-O exit` notes itself in `exits`.
        let script = """
            #!/bin/sh
            S='\(folder.directory.path)'
            for last; do :; done
            case " $* " in
            *" -G "*)
              [ -e "$S/resolve-hangs" ] && exec sleep 600
              printf 'hostname box\\nuser ci\\nport 22\\n'; exit 0 ;;
            *" -O check "*)
              [ -e "$S/check-hangs" ] && exec sleep 600
              if [ -s "$S/master" ] && kill -0 "$(cat "$S/master")" 2>/dev/null; then
                echo "Master running (pid=$(cat "$S/master"))" >&2; exit 0
              fi
              echo "Control socket connect: No such file or directory" >&2; exit 255 ;;
            *" -O exit "*)
              echo exit >>"$S/exits"
              [ -e "$S/exit-fails" ] && exit 255
              [ -s "$S/master" ] && kill "$(cat "$S/master")" 2>/dev/null
              rm -f "$S/master"; exit 0 ;;
            *" ControlMaster=yes "*)
              for a; do case $a in ControlPath=*) p=${a#ControlPath=}; p=${p#\\"}; p=${p%\\"} ;; esac; done
              if [ -e "$S/asks" ]; then "$SSH_ASKPASS" "ci@box's password: " >/dev/null || exit 255; fi
              echo $$ >"$S/master"; echo $$ >>"$S/masters"; : >"$p"; exec sleep 600 ;;
            *) exec /bin/sh -c "$last" ;;
            esac
            """
        try script.write(toFile: options.executable, atomically: true, encoding: .utf8)
        chmod(options.executable, 0o700)
    }

    func connection(idleLimit: Duration = .seconds(60), answer: AskpassAnswer = .cancel) -> SSHConnection {
        var options = options
        options.idleLimit = idleLimit
        return SSHConnection(
            target: target,
            command: RemoteCommand(["true"]),
            options: options,
            directory: folder.directory,
            askpass: askpass,
            prompts: { _ in answer }
        )
    }

    func touch(_ name: String) {
        FileManager.default.createFile(atPath: folder.directory.file(name), contents: nil)
    }

    func lines(of name: String) -> [Substring] {
        ((try? String(contentsOfFile: folder.directory.file(name), encoding: .utf8)) ?? "").split(separator: "\n")
    }

    @Test func configThatTakesTooLongIsTriedAgainNotTheUsersToFix() async throws {
        touch("resolve-hangs")
        let link = connection()
        await #expect(throws: SSHFailure.timedOut) { try await link.resolve() }
        await #expect(throws: SSHFailure.timedOut) { try await link.signIn(interactive: false) }
        #expect(SSHFailure.timedOut.retriesOnItsOwn)
        await link.close()
    }

    @Test func controlThatDoesNotAnswerTheCheckInTimeIsNotStopped() async throws {
        let link = connection()
        let socket = try await link.signIn(interactive: false)
        let control = try #require(lines(of: "master").first.flatMap { Int32($0) })
        touch("check-hangs")
        #expect(await !link.isHealthy())
        await #expect(throws: SSHFailure.timedOut) { try await link.signIn(interactive: false) }
        #expect(kill(control, 0) == 0)
        #expect(lines(of: "exits").isEmpty)
        try FileManager.default.removeItem(atPath: folder.directory.file("check-hangs"))
        #expect(try await link.signIn(interactive: false) == socket)
        #expect(lines(of: "masters").count == 1)
        await link.close()
    }

    @Test func silentControlThatSignedInUnaskedIsStartedAnew() async throws {
        let link = connection()
        let socket = try await link.signIn(interactive: true)
        #expect(await link.giveUpSilentControl { true })
        #expect(await link.isHealthy())
        #expect(await !link.giveUpSilentControl { false })
        #expect(await !link.isHealthy())
        #expect(try await link.signIn(interactive: false) == socket)
        #expect(lines(of: "masters").count == 2)
        #expect(FileManager.default.fileExists(atPath: socket))
        await link.close()
    }

    @Test func silentControlThatAskedTheUserStays() async throws {
        touch("asks")
        let link = connection(answer: .text("secret"))
        let socket = try await link.signIn(interactive: true)
        let hasLooked = Shared(false)
        let hasAnswered = await link.giveUpSilentControl {
            hasLooked.withLock { $0 = true }
            return true
        }
        #expect(!hasAnswered)
        #expect(!hasLooked.withLock { $0 })
        #expect(await link.isHealthy())
        #expect(try await link.signIn(interactive: false) == socket)
        #expect(lines(of: "masters").count == 1 && lines(of: "exits").isEmpty)
        await link.close()
    }

    @Test func silentControlOfAnotherConnectionStays() async throws {
        let (owner, guest) = (connection(), connection())
        let socket = try await owner.signIn(interactive: false)
        #expect(try await guest.signIn(interactive: false) == socket)
        #expect(await !guest.giveUpSilentControl { false })
        #expect(await owner.isHealthy())
        #expect(lines(of: "exits").isEmpty)
        await owner.close()
    }

    @Test func controlLeftBehindThatIgnoresSIGTERMIsKilled() async throws {
        // A master whose app is gone, launchd its parent, that ignores SIGTERM and does not exit when asked.
        let orphan = try await runToEnd(
            "/bin/sh",
            ["-c", "(trap '' TERM; exec sleep 600) >/dev/null 2>&1 </dev/null & echo $!"],
            environment: ["PATH": "/usr/bin:/bin"]
        )
        let pid = try #require(Int32(orphan.output.trimmingCharacters(in: .whitespacesAndNewlines)))
        let start = try #require(LeftBehindControls.start(of: pid))
        defer { if LeftBehindControls.start(of: pid) == start { kill(pid, SIGKILL) } }
        #expect(await eventually { LeftBehindControls.isLeftBehind(pid) })
        try "\(pid)\n".write(toFile: folder.directory.file("master"), atomically: true, encoding: .utf8)
        touch("exit-fails")
        let ownPath = folder.directory.file(ControlSocketName.of(target, options))
        FileManager.default.createFile(atPath: ownPath, contents: nil)
        let link = connection()
        #expect(try await link.signIn(interactive: false) == ownPath)
        #expect(lines(of: "exits").count == 1)
        #expect(await eventually { LeftBehindControls.start(of: pid) != start })
        await link.close()
    }

    @Test func uploadThatStopsMovingTimesOut() async throws {
        let link = connection(idleLimit: .seconds(1))
        // A command that reads nothing: the pipe fills and nothing moves after.
        await #expect(throws: SSHFailure.timedOut) {
            try await link.run(RemoteCommand(["sleep", "600"]), input: Array(repeating: 7, count: 4 << 20), limit: nil)
        }
        #expect(SSHFailure.timedOut.retriesOnItsOwn)
        await link.close()
    }

    @Test func runWithoutALimitGoesOnPastTheIdleLimitWhileBytesMove() async throws {
        let link = connection(idleLimit: .seconds(1))
        let slow = RemoteCommand([
            "/bin/sh", "-c", "cat >/dev/null; for i in 1 2 3 4 5 6 7 8; do echo $i; sleep 0.25; done",
        ])
        let run = try await link.run(slow, input: Array(repeating: 7, count: 1 << 20), limit: nil)
        #expect(run.status == 0)
        #expect(run.output.split(separator: "\n") == ["1", "2", "3", "4", "5", "6", "7", "8"])
        await link.close()
    }
}
