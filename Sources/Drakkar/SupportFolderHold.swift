import AppKit
import DrakkarHost
import DrakkarModel
import DrakkarServices

@MainActor
protocol SupportFolderHoldDelegate: AnyObject {
    var requestedFolders: [URL] { get }
    /// Starts this Drakkar after all: the one that held the folder quit.
    func startHere(on folder: AppSupportFolder)
    func handle(_ request: LaunchRequest)
}

/// One Drakkar per data folder: this one's hold on its folder until it quits, or its handing over to the one that
/// holds it.
@MainActor
final class SupportFolderHold {
    private let log = DrakkarLog(.app)
    private let folder: AppSupportFolder
    private weak var delegate: (any SupportFolderHoldDelegate)?
    private var instance: InstanceLock?
    /// The mark of this run, ended at a clean quit (``AppLog/beginRun(of:)``).
    private var runMarker: RunMarker?
    private var channel: InstanceChannel?
    /// The Drakkar this launch hands over to and gives way to while it quits.
    private var handingOver: NSRunningApplication?

    init(folder: AppSupportFolder, delegate: any SupportFolderHoldDelegate) {
        self.folder = folder
        self.delegate = delegate
    }

    /// Lets the Drakkar this launch hands over to come forward, once macOS made this one active.
    func giveWay() {
        if let handingOver { NSApp.yieldActivation(to: handingOver) }
    }

    func stopListening() {
        channel?.stop()
    }

    func endRun() {
        runMarker?.end()
    }

    /// Takes the data folder for this Drakkar; when another one holds it, hands that one the folders
    /// of this launch, brings it forward and quits.
    ///
    /// - Returns: `false` when this launch quits.
    func claim() -> Bool {
        let claim: InstanceLock.Claim
        do {
            claim = try InstanceLock.claim(folder)
        } catch {
            // Better a second Drakkar than none at all.
            log.error("Data folder not held", error: error)
            return true
        }
        switch claim {
        case .owner(let lock):
            hold(lock)
            return true
        case .taken(let pid):
            handOver(to: pid)
            return false
        }
    }

    func hold(_ lock: InstanceLock) {
        instance = lock
        // Only the Drakkar that holds the folder marks its run: a launch that hands over would find the holder's.
        runMarker = AppLog.beginRun(of: folder)
        listenForLaunches(holding: lock)
    }

    private func handOver(to pid: pid_t?) {
        log.notice("Data folder held by pid \(pid ?? 0); handing this launch over")
        let running = pid.flatMap { NSRunningApplication(processIdentifier: $0) }
        handingOver = running
        // macOS brings an app forward only when the active one gives way to it.
        if let running, NSApp.isActive { NSApp.yieldActivation(to: running) }
        let request = LaunchRequest(folders: (delegate?.requestedFolders ?? []).map { $0.path(percentEncoded: false) })
        Task {
            var claimed: InstanceLock?
            do {
                try await InstanceChannel.send(request, to: folder, waitingUpTo: .seconds(5))
            } catch {
                log.error("Launch not handed over", error: error)
                // A holder that was quitting has let the folder go by now: this launch carries on.
                if case .owner(let lock)? = try? InstanceLock.claim(folder) { claimed = lock }
            }
            let holderRunning = running.map { !$0.isTerminated } ?? false
            switch LaunchHandover.next(holderRunning: holderRunning, claimedFolder: claimed != nil) {
            case .startHere:
                guard let claimed else { break }
                handingOver = nil
                hold(claimed)
                delegate?.startHere(on: folder)
                return
            case .bringForwardAndQuit:
                if let running { await bringForward(running, folders: request.folders) }
            case .quit:
                break
            }
            NSApp.terminate(nil)
        }
    }

    /// Brings `running` forward through Launch Services, which does so even for a launch that never was
    /// active, such as one from a terminal. `activate()`, the holder's own included, is only a request,
    /// which macOS grants only while this launch is active and gives way to it (``handOver(to:)``).
    ///
    /// Should the holder quit just before, Launch Services starts a Drakkar in its place: with this
    /// launch's environment and `folders` it runs as this launch would have, on the same data folder.
    private func bringForward(_ running: NSRunningApplication, folders: [String]) async {
        guard !running.isTerminated else { return }
        guard let bundle = LaunchHandover.bundleToOpen(holderBundle: running.bundleURL) else {
            if !running.activate() { log.notice("Running Drakkar not brought forward") }
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        // Another copy of Drakkar that runs holds another data folder.
        configuration.allowsRunningApplicationSubstitution = false
        configuration.arguments = folders
        configuration.environment = ProcessInfo.processInfo.environment
        do {
            _ = try await NSWorkspace.shared.openApplication(at: bundle, configuration: configuration)
        } catch {
            log.error("Running Drakkar not brought forward", error: error)
        }
    }

    private func listenForLaunches(holding lock: InstanceLock) {
        let channel: InstanceChannel
        do {
            channel = try InstanceChannel.listen(in: folder, holding: lock)
        } catch {
            log.error("Later launches not heard", error: error)
            return
        }
        self.channel = channel
        Task { [weak self, requests = channel.requests] in
            for await request in requests {
                self?.delegate?.handle(request)
            }
        }
    }
}
