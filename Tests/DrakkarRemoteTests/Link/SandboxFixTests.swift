import DrakkarMachineLink
import DrakkarProtocol
import Testing

@testable import DrakkarRemote

/// The check's facts about Claude Code's sandbox on a server, and the command that gives it what it lacks.
@MainActor
struct SandboxFixTests {
    /// What the check prints on Ubuntu 24.04 as it comes, after the marker.
    static let ubuntu = """
        drakkar-check 1
        os=Linux
        arch=aarch64
        libc=glibc
        tool=git:/usr/bin/git
        sysctl=kernel/apparmor_restrict_unprivileged_userns:1
        sysctl=kernel/unprivileged_userns_clone:1
        sysctl=user/max_user_namespaces:15335
        """

    @Test func theCheckReadsTheSettingsAndTheTry() throws {
        let fresh = try #require(ServerCheck(parsing: Self.ubuntu))
        #expect(fresh.sandbox == SandboxCheck(bwrap: false, socat: false, userNamespaces: .deniedByAppArmor))
        let installed = try #require(
            ServerCheck(parsing: Self.ubuntu + "\ntool=bwrap:/usr/bin/bwrap\ntool=socat:/usr/bin/socat\nbwrap-runs=0")
        )
        #expect(installed.sandbox == SandboxCheck(bwrap: true, socat: true, userNamespaces: .deniedByAppArmor))
        let fixed = try #require(
            ServerCheck(parsing: Self.ubuntu + "\ntool=bwrap:/usr/bin/bwrap\ntool=socat:/usr/bin/socat\nbwrap-runs=1")
        )
        #expect(fixed.sandbox.isReady)
    }

    @Test func oneCommandInstallsWhatIsMissingAndLetsBwrapThrough() throws {
        let fresh = try #require(ServerCheck(parsing: Self.ubuntu))
        let fix = try #require(FixCommand.sandbox(fresh.sandbox, on: .glibc))
        #expect(fix.runs.prefix(2) == ["/bin/sh", "-c"] && fix.runs.suffix(3) == ["sh", "bubblewrap", "socat"])
        let script = fix.runs[2]
        #expect(script.hasPrefix("apt-get update && apt-get install -y \"$@\" && b=$(command -v bwrap) && "))
        #expect(script.hasSuffix("apparmor_parser -r \(FixCommand.bwrapProfilePath)"))
        #expect(fix.shown.hasPrefix("sudo apt-get update && sudo apt-get install -y bubblewrap socat && "))

        // Installed, still restricted: the profile alone.
        let profile = FixCommand.sandbox(
            SandboxCheck(bwrap: true, socat: true, userNamespaces: .deniedByAppArmor),
            on: .glibc
        )
        #expect(profile == FixCommand.bwrapProfile)
        // No AppArmor in the way: the packages alone, by apk on Alpine.
        let alpine = FixCommand.sandbox(SandboxCheck(bwrap: true, socat: false, userNamespaces: .allowed), on: .musl)
        #expect(alpine?.runs == ["apk", "add", "socat"])
        // Nothing a command can change without changing what the system's owner chose.
        #expect(
            FixCommand.sandbox(SandboxCheck(bwrap: true, socat: true, userNamespaces: .deniedBySysctl), on: .glibc)
                == nil
        )
        #expect(FixCommand.sandbox(SandboxCheck(bwrap: true, socat: true, userNamespaces: .allowed), on: .glibc) == nil)
    }

    /// The profile names `bwrap` where the server finds it, in quotes, from words of the Mac's own; it goes through
    /// the user's login shell in single quotes, where fish reads `\` and csh `!`.
    @Test func theProfileSurvivesAnyLoginShell() {
        let line = FixCommand.bwrapProfile.run.line
        #expect(!line.contains("\\\\") && !line.contains("!") && !line.contains("\n"))
        #expect(FixCommand.bwrapProfile.runs == ["/bin/sh", "-c", FixCommand.bwrapProfileScript])
        #expect(
            FixCommand.bwrapProfileScript.contains("echo 'profile drakkar-bwrap \"'\"$b\"'\" flags=(unconfined) {'")
        )
        #expect(FixCommand.bwrapProfileScript.contains("echo '  userns,'"))
    }

    /// Without a terminal sudo keeps the password for the process that asked: the second sudo is that shell's child.
    @Test func theSecondSudoIsAChildOfTheShell() {
        let line = FixCommand.linger(shownAs: "deploy").run.line
        #expect(line.contains("sudo -S -p") && line.contains("-v && sudo -n \"$@\" </dev/null"))
        #expect(!line.contains("exec sudo"))
    }
}
