import DrakkarProtocol
import Testing

/// What the sandbox's check makes of the values `/proc/sys` holds on the systems Drakkar meets.
struct SandboxCheckTests {
    /// Reads the settings as the files hold them: a number and a line break.
    static func settings(_ files: [String: String]) -> SandboxCheck.Settings {
        var settings = SandboxCheck.Settings()
        for (file, value) in files { settings.set(file, to: value) }
        return settings
    }

    /// Ubuntu 24.04 as it comes: AppArmor restricts the namespaces of unprivileged users.
    static let ubuntu = settings([
        "kernel/apparmor_restrict_unprivileged_userns": "1\n", "kernel/unprivileged_userns_clone": "1\n",
        "user/max_user_namespaces": "15335\n",
    ])

    @Test func ubuntuRestrictsUntilAProfileLetsBwrapThrough() {
        #expect(SandboxCheck.userNamespaces(bwrapRan: false, settings: Self.ubuntu) == .deniedByAppArmor)
        // Before bubblewrap is there, what stops it is already known.
        #expect(SandboxCheck.userNamespaces(bwrapRan: nil, settings: Self.ubuntu) == .deniedByAppArmor)
        // The profile leaves the setting on: the try decides.
        #expect(SandboxCheck.userNamespaces(bwrapRan: true, settings: Self.ubuntu) == .allowed)
    }

    @Test func debianAndTurnedOffNamespacesAreTheSystemsSetting() {
        let debian = Self.settings(["kernel/unprivileged_userns_clone": "0\n", "user/max_user_namespaces": "63472\n"])
        #expect(SandboxCheck.userNamespaces(bwrapRan: false, settings: debian) == .deniedBySysctl)
        let none = Self.settings(["user/max_user_namespaces": "0\n"])
        #expect(SandboxCheck.userNamespaces(bwrapRan: nil, settings: none) == .deniedBySysctl)
        // A setting that turns them off wins over AppArmor's, which a profile cannot get past then.
        var both = Self.ubuntu
        both.maxUserNamespaces = "0"
        #expect(SandboxCheck.userNamespaces(bwrapRan: false, settings: both) == .deniedBySysctl)
    }

    @Test func aRefusalNoSettingExplainsIsDenied() {
        // Alpine in a container: no AppArmor, namespaces on, and seccomp refuses `unshare`.
        let alpine = Self.settings(["user/max_user_namespaces": "63472\n"])
        #expect(SandboxCheck.userNamespaces(bwrapRan: false, settings: alpine) == .denied)
        #expect(SandboxCheck.userNamespaces(bwrapRan: nil, settings: alpine) == .allowed)
        #expect(SandboxCheck.userNamespaces(bwrapRan: true, settings: alpine) == .allowed)
        // A kernel with none of the files.
        #expect(SandboxCheck.userNamespaces(bwrapRan: nil, settings: .init()) == .allowed)
    }

    @Test func readyNeedsBubblewrapSocatAndNamespaces() {
        let ready = SandboxCheck(bwrap: true, socat: true, bwrapRan: true, settings: Self.ubuntu)
        #expect(ready.isReady && ready.missingPackages.isEmpty)
        let noSocat = SandboxCheck(bwrap: true, socat: false, bwrapRan: true, settings: Self.ubuntu)
        #expect(!noSocat.isReady && noSocat.missingPackages == ["socat"])
        let fresh = SandboxCheck(bwrap: false, socat: false, bwrapRan: nil, settings: Self.ubuntu)
        #expect(fresh.missingPackages == ["bubblewrap", "socat"] && fresh.userNamespaces == .deniedByAppArmor)
    }

    @Test func otherFilesAndBlankValuesChangeNothing() {
        var settings = SandboxCheck.Settings()
        settings.set("kernel/hostname", to: "box\n")
        settings.set("user/max_user_namespaces", to: "  42 \n")
        #expect(settings == SandboxCheck.Settings(maxUserNamespaces: "42"))
    }
}
