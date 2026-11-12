import DrakkarModel
import DrakkarProtocol

/// Looks at whether Claude Code's sandbox can start on this machine: bubblewrap and socat on the `PATH`, and a try
/// of bubblewrap with every namespace the sandbox makes.
enum SandboxProbe {
    /// How long the try may take: it runs `true`.
    static let probeTimeout = Duration.seconds(10)

    /// Looks now.
    ///
    /// - Parameter processes: Runs the try of `bwrap`.
    /// - Returns: What was found.
    static func current(processes: any ProcessRunner) async -> SandboxCheck {
        let bwrap = Executables.find("bwrap")
        var ran: Bool?
        if let bwrap {
            let request = ProcessRequest(
                executable: bwrap,
                arguments: SandboxCheck.probeArguments,
                timeout: probeTimeout
            )
            ran = (try? await processes.run(request))?.status == 0
        }
        return SandboxCheck(
            bwrap: bwrap != nil,
            socat: Executables.find("socat") != nil,
            bwrapRan: ran,
            settings: settings()
        )
    }

    /// The settings as `/proc/sys` holds them now.
    static func settings() -> SandboxCheck.Settings {
        var settings = SandboxCheck.Settings()
        for file in SandboxCheck.Settings.files {
            guard let bytes = try? POSIX.readAll("/proc/sys/\(file)"),
                let text = String(validating: bytes, as: UTF8.self)
            else { continue }
            settings.set(file, to: text)
        }
        return settings
    }
}

extension LinuxPlatform {
    package func sandboxCheck() async -> SandboxCheck? {
        await SandboxProbe.current(processes: processes)
    }
}
