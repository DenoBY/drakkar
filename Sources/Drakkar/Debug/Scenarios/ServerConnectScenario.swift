#if DEBUG
import AppKit
import DrakkarCore
import DrakkarRemote
import DrakkarState
import DrakkarUI
import Foundation

/// Connect a server on a Linux server of the run's own (`Scripts/scenario_server.sh`): the server's host key, the
/// setup's requirements, the install of this build's drakkar-host from the app, the machine online with its setup not
/// finished on Welcome and in Settings › Machines; after ⌘Q, the next launch reaches it again by the `hostId` it kept.
///
/// The server has no Claude account and no curl: Claude Code's install fails at once with the reason, and the user
/// closes the setup there with Esc, as its card allows.
enum ServerConnectScenario {
    static let scenario = Scenario(
        block: .machines,
        covers: ScenarioPaths(
            "Sources/Drakkar/ServerWiring.swift",
            "Sources/Drakkar/MacName.swift",
            "Sources/Drakkar/MachineLinkWindows.swift",
            "Sources/Drakkar/Debug/Scenarios/ServerProbes.swift",
            "Sources/DrakkarCore/Machines/",
            "Sources/DrakkarServices/Persistence/MachineListStore.swift",
            "Sources/DrakkarServices/Agents/MacPublicKey.swift",
            "Sources/DrakkarMachineLink/",
            "Sources/DrakkarRemote/",
            "Sources/DrakkarState/MachineScreens/ConnectServerModel.swift",
            "Sources/DrakkarUI/Machines/ConnectServerView.swift",
            "Sources/DrakkarUI/Components/LiteralText.swift",
            "Sources/DrakkarUI/Machines/MachineCard.swift",
            "Sources/DrakkarState/MachineScreens/MachineCardForm.swift",
            "Sources/DrakkarState/MachineScreens/MachineModels.swift",
            "Sources/DrakkarState/MachineScreens/MachineDetail.swift",
            "Sources/DrakkarUI/Machines/MachineParts.swift",
            "Sources/DrakkarUI/Machines/MachineLoadingLine.swift",
            "Sources/DrakkarUI/Components/Spinner.swift",
            "Sources/DrakkarUI/Components/KitRadio.swift",
            "Sources/DrakkarUI/Components/KitAlertMark.swift",
            "Sources/DrakkarState/MachineScreens/MachineSetupModel.swift",
            "Sources/DrakkarUI/Machines/MachineSetupView.swift",
            "Sources/DrakkarState/MachineScreens/MachineSetupOpening.swift",
            "Sources/DrakkarUI/Machines/MachineSetupOpeningView.swift",
            "Sources/DrakkarUI/Machines/MachineSetupTaskView.swift",
            "Sources/DrakkarUI/Machines/SetupStepParts.swift",
            "Sources/Drakkar/ThisMacFacts.swift",
            "Sources/DrakkarState/MachineScreens/SetupProxy.swift",
            "Sources/DrakkarUI/Machines/SetupProxyChoice.swift",
            "Sources/DrakkarUI/Machines/MachineSheets.swift",
            "Sources/DrakkarUI/Settings/SettingsMachinesPage.swift",
            "Sources/DrakkarUI/Welcome/WelcomeSidebar.swift",
            "Sources/DrakkarUI/Welcome/WelcomeWindowController.swift",
            "Sources/DrakkarHost/Agents/Setup/",
            "Sources/DrakkarHost/Claude/Setup/",
            "Sources/DrakkarHostLinux/",
            "Sources/drakkar-host/",
            "Scripts/scenario_server.sh",
            "Scripts/build_host.sh",
            "Tests/DrakkarHostTests/Fixtures/linux-host/scenario.Dockerfile",
            "Tests/DrakkarHostTests/Fixtures/linux-host/entrypoint.sh",
            "Tests/DrakkarHostTests/Fixtures/linux-host/sshd_config",
        ),
        summary:
            "Connect a server on a Docker server: host key, requirements, Install puts this build's drakkar-host there "
            + "and it comes online, Claude Code's install fails without curl and Esc leaves the setup not finished on "
            + "Welcome and in Settings › Machines; after ⌘Q the next launch reaches it again by its saved hostId, This "
            + "Mac's panel tells its system, CPU and this build, Set up git access… makes the server's key and shows it "
            + "with Done, and Cancel setup there removes it with its host",
        launches: 2,
        needsServer: true
    ) { s in
        let server = try await s.prepare("Find the run's server") { try ScenarioServer.ofThisRun() }
        s.ui.exposeSwiftUIAccessibility()
        if s.launch == 1 {
            try await connect(server, s: s)
        } else {
            try await reconnect(server, s: s)
        }
    }

    /// This build, the folder of drakkar-host on the server.
    private static let build = HostBuildName.app()

    // MARK: - First launch

    /// Connects `server` from Welcome up to the setup's Requirements, trusting its host key; returns Welcome's window.
    static func reachRequirements(_ server: ScenarioServer, s: ScenarioContext) async throws -> NSWindow {
        let welcome = try await lookAtWelcome(s)
        try await s.step("Look at the machines") {
        } expect: {
            try s.check(
                s.ui.labels("MACHINES", in: welcome).isEmpty,
                "no MACHINES group without a server",
                got: "one"
            )
            _ = try s.ui.label("Connect a server…", in: welcome)
            let saved = try SavedMachines.read(in: s.root).servers
            try s.check(saved.isEmpty, "no server saved", got: "\(saved.map(\.name))")
        }
        await s.shot("welcome", of: welcome)

        try await s.step("Click Connect a server…") {
            let title = try s.ui.label("Connect a server…", in: welcome)
            let row = try s.found(title.superview, "the row of Connect a server…")
            try s.user.click(at: try UIProbe.emptySpot(of: row), in: welcome)
        } expect: {
            try s.check(s.ui.showsText("SSH HOSTS", in: welcome), "the hosts of the ssh config", got: "no list")
            try s.check(s.ui.showsText(server.name, in: welcome), "\(server.name) in the list", got: "not there")
            try s.check(s.ui.showsText("drakkar@127.0.0.1", in: welcome), "its address", got: "not there")
            let connect = try s.ui.accessibleButton("Connect", in: welcome)
            try s.check(connect.isEnabled, "Connect enabled for the host picked", got: "disabled")
        }
        await s.shot("connect-a-server", of: welcome)

        let fingerprint = try await s.prepare("Read the server's host key") { try await server.hostKeyFingerprint() }
        try await s.step("Click Connect", within: .seconds(30)) {
            try s.user.press(try s.ui.accessibleButton("Connect", in: welcome))
        } expect: {
            try s.check(s.ui.showsText("First connection to 127.0.0.1", in: welcome), "the host key", got: "not yet")
            try s.check(
                s.ui.showsText("ED25519 key fingerprint is \(fingerprint)", in: welcome),
                "the server's own fingerprint",
                got: s.ui.buttonSummary(in: welcome)
            )
            _ = try s.ui.accessibleButton("Trust and connect", in: welcome)
            try s.check(!server.hostKeyTrusted, "the key not trusted yet", got: "in known_hosts")
            // Taller than the list of hosts the card opened with.
            try s.ui.requireMachineCardFits(in: welcome)
        }
        await s.shot("host-key", of: welcome)

        try await s.step("Click Trust and connect", within: .seconds(60)) {
            try s.user.press(try s.ui.accessibleButton("Trust and connect", in: welcome))
        } expect: {
            try s.check(s.ui.showsText("Set up server", in: welcome), "the setup", got: "not yet")
            try s.check(!s.ui.showsText("Connect a server", in: welcome), "Connect a server closed", got: "still up")
            try s.check(server.hostKeyTrusted, "the host key in the config's known_hosts", got: "not there")
            let install = try installButton(in: welcome, s: s)
            try s.check(install.isEnabled, "Install enabled: nothing blocks it", got: "disabled")
            let saved = try SavedMachines.read(in: s.root).servers
            try s.check(saved.map(\.name) == [server.name], "\(server.name) saved", got: "\(saved.map(\.name))")
            try s.check(saved[0].configHost == server.name, "saved as the config's host", got: "\(saved[0])")
            try s.check(saved[0].hostId == nil, "no host id before the host runs", got: saved[0].hostId ?? "")
            try s.ui.requireMachineCardFits(in: welcome)
        }
        return welcome
    }

    private static func lookAtRequirements(
        _ server: ScenarioServer,
        in welcome: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await s.step("Look at what the server has and lacks") {
        } expect: {
            // What the server has and lacks: no curl, bash or ripgrep for Claude Code, no bubblewrap.
            let linux = ["Linux aarch64", "Linux x86_64"].contains { s.ui.showsText($0, in: welcome) }
            try s.check(linux, "Linux and its CPU", got: "not there")
            try s.check(
                s.ui.showsText("Claude Code needs bash, curl, ripgrep, libgcc, libstdc++", in: welcome),
                "what Claude Code lacks",
                got: "not there"
            )
            let sandbox = ["bubblewrap is missing", "bubblewrap and socat are missing"].contains {
                s.ui.showsText("Sandbox for commands: \($0)", in: welcome)
            }
            try s.check(sandbox, "Sandbox for commands: bubblewrap missing", got: "not there")
        }
        await s.shot("requirements", of: welcome)
    }

    /// Connects `server` from Welcome and installs Drakkar there; `atRequirements` runs while the setup shows what the
    /// server has and lacks, before Install.
    static func connect(
        _ server: ScenarioServer,
        s: ScenarioContext,
        atRequirements: (@MainActor (NSWindow) async throws -> Void)? = nil
    ) async throws {
        let welcome = try await reachRequirements(server, s: s)
        try await lookAtRequirements(server, in: welcome, s: s)
        try await atRequirements?(welcome)

        var hostId = ""
        try await s.step("Click Install", within: .seconds(90)) {
            try s.user.press(try installButton(in: welcome, s: s))
        } expect: {
            try s.check(s.ui.showsText("Install Drakkar on the server", in: welcome), "the upload", got: "not there")
            try s.check(s.ui.showsText(build, in: welcome), "the build uploaded", got: "not yet")
            try s.check(s.ui.showsText("Start Drakkar on the server", in: welcome), "the start", got: "not there")
            // Claude Code's line runs only once the host answers.
            try s.check(
                s.ui.showsText("The server lacks curl.", in: welcome),
                "Claude Code's install failed for want of curl",
                got: "not yet"
            )
            let saved = try SavedMachines.read(in: s.root).servers.first
            hostId = try s.found(saved?.hostId, "the host id saved once the host answered")
            try s.check(saved?.lastSeen != nil, "when it was last seen", got: "never")
            try s.check(saved?.setupFinished == false, "the setup not finished", got: "finished")
            try s.ui.requireMachineCardFits(in: welcome)
        }
        await s.shot("installed", of: welcome)

        try await s.step("Look at the server") {
        } expect: {
            let builds = try await server.run("ls ~/.drakkar-host/bin")
            try ScenarioCheckFailure.requireEqual(builds, build, "the one build in ~/.drakkar-host/bin")
            // The build is letters, digits and `. _ + -` (HostBuildName): quoted all the same.
            _ = try await server.run("test -x ~/.drakkar-host/bin/'\(build)'/drakkar-host")
            let id = try await server.run("head -n 1 ~/.drakkar-host/state/host-id")
            try ScenarioCheckFailure.requireEqual(id, hostId, "the server's host id, the one saved")
        }

        // Close shows only once the setup is done: before that Esc closes the card. The card hears Esc in a local
        // monitor, which a key sent straight to the window passes by.
        try await s.step("Press Esc") {
            s.user.postKey("\u{1b}", [], in: welcome)
        } expect: {
            try s.check(!s.ui.showsText("Set up server", in: welcome), "the setup closed", got: "still up")
            _ = try s.ui.label("MACHINES", in: welcome)
            try requireMachineRows(in: welcome, server: server, s: s)
        }
        await s.shot("machines", of: welcome)

        let settings = try await openMachines(from: welcome, server: server, s: s)
        await s.shot("settings-machines", of: settings)
        try await s.quitForNextLaunch(from: welcome)
    }

    // MARK: - Second launch

    private static func reconnect(_ server: ScenarioServer, s: ScenarioContext) async throws {
        let before = try await s.prepare("Read the machine list the first launch saved") {
            let saved = try SavedMachines.read(in: s.root).servers
            try s.check(saved.count == 1, "one server", got: "\(saved.count)")
            return saved[0]
        }
        let hostId = try s.found(before.hostId, "the saved host id")
        let welcome = try await lookAtWelcome(s)
        try await s.step("Look at the machines") {
        } expect: {
            _ = try s.ui.label("MACHINES", in: welcome)
            try requireMachineRows(in: welcome, server: server, s: s)
        }
        await s.shot("welcome", of: welcome)

        let settings = try await openMachines(from: welcome, server: server, s: s)
        await s.shot("settings-machines", of: settings)
        try await lookAtThisMac(back: server, in: settings, s: s)
        try await continueSetup(server, in: settings, s: s)
        try await setUpGitAccess(server, in: settings, s: s)

        try await s.step("Look at the machine list and the server", within: .seconds(30)) {
        } expect: {
            let saved = try SavedMachines.read(in: s.root).servers
            try s.check(saved.count == 1, "still one server", got: "\(saved.count)")
            try ScenarioCheckFailure.requireEqual(saved[0].hostId ?? "", hostId, "the host id kept")
            // Kept to the second: the quit before and this launch's connect may share one.
            let seen = try s.found(saved[0].lastSeen, "when it was last seen")
            try s.check(seen >= (before.lastSeen ?? .distantPast), "seen again by this launch", got: "\(seen)")
            let id = try await server.run("head -n 1 ~/.drakkar-host/state/host-id")
            try ScenarioCheckFailure.requireEqual(id, hostId, "the same host on the server")
            let builds = try await server.run("ls ~/.drakkar-host/bin")
            try ScenarioCheckFailure.requireEqual(builds, build, "the host the first launch installed, no other")
        }
        try await cancelSetup(server, in: settings, s: s)
    }

    /// Cancel setup of a server with the host on it: Remove machine asks with Stop and Delete ticked, and Remove takes
    /// the server off the list and the host off the server.
    private static func cancelSetup(_ server: ScenarioServer, in settings: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Click Continue setup…", within: .seconds(60)) {
            try s.user.press(try s.ui.accessibleButton("Continue setup…", in: settings))
        } expect: {
            try s.check(s.ui.showsText("Set up server", in: settings), "the setup again", got: "not up")
            _ = try s.ui.accessibleButton("Cancel setup", in: settings)
        }
        try await s.step("Click Cancel setup") {
            try s.user.press(try s.ui.accessibleButton("Cancel setup", in: settings))
        } expect: {
            try s.check(!s.ui.showsText("Set up server", in: settings), "the setup closed", got: "still up")
            try s.check(s.ui.showsText("Remove \(server.name)?", in: settings), "Remove machine", got: "not up")
            let boxes = try ServerPlaceScenario.boxes(in: settings, s: s).map(\.value)
            try s.check(boxes == ["on", "on"], "Stop and Delete ticked", got: "\(boxes)")
            try s.ui.requireMachineCardFits(in: settings)
        }
        await s.shot("cancel-setup", of: settings)
        try await s.step("Click Remove", within: .seconds(60)) {
            try s.user.press(try s.ui.accessibleButton("Remove", in: settings))
        } expect: {
            let saved = try SavedMachines.read(in: s.root).servers
            try s.check(saved.isEmpty, "\(server.name) gone from the machine list", got: "\(saved.map(\.name))")
            let folder = try await server.run("test -e ~/.drakkar-host && echo there || echo gone")
            try ScenarioCheckFailure.requireEqual(folder, "gone", "~/.drakkar-host on \(server.name)")
        }
    }

    /// The panel of the setup closed at Install says where it stopped; Continue setup… opens the setup again, which
    /// Esc closes as before.
    private static func continueSetup(_ server: ScenarioServer, in settings: NSWindow, s: ScenarioContext) async throws
    {
        let stopped =
            "Setup stopped at Install. Agents can't start on the server until it's done; what's set up already stays."
        try await s.step("Look at \(server.name)'s panel", within: .seconds(30)) {
        } expect: {
            try s.check(s.ui.showsText(stopped, in: settings), "where its setup stopped", got: "not there")
            try s.check(s.ui.showsText("not yet", in: settings), "its sign-in not made yet", got: "not there")
            // The setup stopped before Git access: the server has no key, and its link sets git access up.
            try s.check(s.ui.showsText("No key yet", in: settings), "Git access without a key", got: "not there")
            _ = try s.ui.accessibleButton("Set up git access…", in: settings)
            let saved = try SavedMachines.read(in: s.root).servers.first
            try ScenarioCheckFailure.requireEqual(saved?.setupStep ?? "none", "install", "the step kept")
        }
        try await s.step("Click Continue setup…", within: .seconds(60)) {
            try s.user.press(try s.ui.accessibleButton("Continue setup…", in: settings))
        } expect: {
            try s.check(s.ui.showsText("Set up server", in: settings), "the setup again", got: "not up")
            // The card is up from the click; the shot is of the step it opened on.
            try s.check(!s.ui.showsText("Loading from the server…", in: settings), "the setup loaded", got: "loading")
        }
        await s.shot("continue-setup", of: settings)
        try await s.step("Press Esc") {
            s.user.postKey("\u{1b}", [], in: settings)
        } expect: {
            try s.check(!s.ui.showsText("Set up server", in: settings), "the setup closed", got: "still up")
        }
    }

    /// This Mac's panel: always on, the system its host told and the CPU this build runs as, and this build; a click
    /// on `server` shows its panel again.
    private static func lookAtThisMac(back server: ScenarioServer, in settings: NSWindow, s: ScenarioContext)
        async throws
    {
        #if arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "x86_64"
        #endif
        try await s.step("Click This Mac", within: .seconds(30)) {
            try s.user.press(try s.ui.accessibleButton("This Mac", in: settings))
        } expect: {
            let names = s.ui.accessibleElements(in: settings).map(\.name)
            let headline = names.first { $0.hasPrefix("always on · ") }
            try s.check(
                headline?.hasSuffix(" · \(architecture)") == true && headline != "always on · \(architecture)",
                "always on, the system This Mac's host told and the CPU \(architecture)",
                got: headline ?? "none"
            )
            try s.check(s.ui.showsText(build, in: settings), "this build in the Drakkar row", got: "not there")
        }
        await s.shot("this-mac", of: settings)
        try await s.step("Click \(server.name)") {
            try s.user.press(try s.ui.accessibleButton(server.name, in: settings))
        } expect: {
            try s.check(
                !s.ui.accessibleElements(in: settings).contains { $0.name.hasPrefix("always on · ") },
                "This Mac's panel gone",
                got: "still shown"
            )
            _ = try s.ui.accessibleButton("Set up git access…", in: settings)
        }
    }

    /// Set up git access… of a server without a key: its card makes the key on the server and shows it; Done closes
    /// it, and the panel has the key.
    private static func setUpGitAccess(_ server: ScenarioServer, in settings: NSWindow, s: ScenarioContext)
        async throws
    {
        try await s.step("Click Set up git access…", within: .seconds(60)) {
            try s.user.press(try s.ui.accessibleButton("Set up git access…", in: settings))
        } expect: {
            try s.check(s.ui.showsText("Key for this server", in: settings), "the card's key", got: "not up")
            let key = try await server.run("cat ~/.ssh/id_ed25519.pub 2>/dev/null || true")
            try s.check(key.hasPrefix("ssh-ed25519 "), "a key made on \(server.name)", got: key.isEmpty ? "none" : key)
            try s.check(s.ui.showsText(key, in: settings), "the key of \(server.name) in the card", got: "another")
            _ = try s.ui.accessibleButton("Done", in: settings)
            try s.ui.requireMachineCardFits(in: settings)
        }
        await s.shot("git-access", of: settings)
        try await s.step("Click Done", within: .seconds(30)) {
            try s.user.press(try s.ui.accessibleButton("Done", in: settings))
        } expect: {
            try s.check(s.ui.accessibleButtons("Done", in: settings).isEmpty, "the card closed", got: "still up")
            try s.check(!s.ui.showsText("No key yet", in: settings), "Git access with the key", got: "No key yet")
            _ = try s.ui.accessibleButton("Show key", in: settings)
        }
    }

    // MARK: - Shared

    /// The Welcome window a launch without projects opens on.
    private static func lookAtWelcome(_ s: ScenarioContext) async throws -> NSWindow {
        var shown: NSWindow?
        try await s.step("Look at the Welcome window") {
        } expect: {
            shown = try s.found(
                NSApp.windows.first { $0.isVisible && $0.windowController is WelcomeWindowController },
                "the Welcome window"
            )
        }
        return try s.found(shown, "the Welcome window")
    }

    /// The setup's Install: the footer's, after the step of that name in the list on the left.
    static func installButton(
        in welcome: NSWindow,
        s: ScenarioContext
    ) throws(ScenarioCheckFailure) -> AccessibleElement {
        let buttons = s.ui.accessibleButtons("Install", in: welcome)
        return try s.found(buttons.last, "Install", got: s.ui.buttonSummary(in: welcome))
    }

    /// Fails unless Welcome's MACHINES group lists this Mac, then the server.
    private static func requireMachineRows(
        in welcome: NSWindow,
        server: ScenarioServer,
        s: ScenarioContext
    ) throws(ScenarioCheckFailure) {
        let rows = s.ui.views(in: welcome).compactMap { $0 as? WelcomeNavRow }.compactMap { $0.accessibilityLabel() }
        try ScenarioCheckFailure.requireEqual(rows, ["This Mac", server.name], "the machines of the group")
    }

    /// Opens Settings with ⌘, and its Machines page, where the server is online with its setup not finished.
    static func openMachines(
        from welcome: NSWindow,
        server: ScenarioServer,
        status: String = "setup not finished",
        s: ScenarioContext
    ) async throws -> NSWindow {
        var shown: NSWindow?
        try await s.step("Press ⌘, (Settings…)") {
            try s.user.press(",", .command, in: welcome)
        } expect: {
            let found = try s.found(
                NSApp.windows.first { $0.isVisible && $0.windowController is SettingsWindowController },
                "the Settings window"
            )
            // Its pages are SwiftUI's, laid out after the window shows.
            _ = try s.ui.accessibleButton("Machines", in: found)
            shown = found
        }
        let settings = try s.found(shown, "the Settings window")
        try await s.prepare("Settings has the keyboard") {
            // Behind other apps Settings never gets the keyboard, and a click in it means the user is there: the
            // cards its links bring up go over it.
            s.app.store.appWindows.isSettingsInFront = true
        }
        // A later launch connects at start: the host may take a moment to answer. Only a host that answered, and is
        // the one of the saved hostId, reads "setup not finished": before it is "connecting" or "offline since …",
        // another host "new Drakkar install".
        try await s.step("Click Machines", within: .seconds(45)) {
            try s.user.press(try s.ui.accessibleButton("Machines", in: settings))
        } expect: {
            let row = try s.ui.accessibleButton(server.name, in: settings)
            try ScenarioCheckFailure.requireEqual(row.value, status, "\(server.name)'s status")
            _ = try s.ui.accessibleButton("This Mac", in: settings)
            // The port is the ssh config's, not ssh's default.
            try s.check(
                s.ui.accessibleElements(in: settings).contains {
                    $0.name.hasPrefix("\(status) · ") && $0.name.contains("drakkar@127.0.0.1:\(server.port) ")
                },
                "the headline of \(server.name): its status, address and the config's port \(server.port)",
                got: s.ui.accessibleElements(in: settings).first { $0.name.hasPrefix("\(status) · ") }?.name
                    ?? "none"
            )
            // What its host told of its machine: the system after the status, how long the host is up, and that no
            // systemd keeps it (the server is a container without one).
            let names = s.ui.accessibleElements(in: settings).map(\.name)
            try s.check(
                names.contains { $0.hasPrefix("\(status) · Alpine Linux") },
                "the system \(server.name)'s host tells, after its status",
                got: names.first { $0.hasPrefix("\(status) · ") } ?? "none"
            )
            try s.check(
                names.contains { $0.contains(" · up ") },
                "how long the host on \(server.name) is up",
                got: names.first { $0.contains("(") && $0.contains(")") } ?? "none"
            )
            try s.check(names.contains("No systemd"), "the warning of a server without systemd", got: "none")
        }
        return settings
    }
}
#endif
