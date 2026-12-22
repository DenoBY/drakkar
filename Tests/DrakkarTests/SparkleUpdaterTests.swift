import DrakkarState
import Foundation
import Sparkle
import Testing

@testable import Drakkar

@Suite("SparkleUpdater: what Sparkle calls becomes the app's events")
struct SparkleUpdaterTests {
    private final class Heard {
        var events: [AppUpdaterEvent] = []
    }

    private let heard = Heard()
    private let updater: SparkleUpdater
    /// Never started: the delegate's methods only take it.
    private let sparkle: SPUUpdater

    init() {
        updater = SparkleUpdater { [heard] in heard.events.append($0) }
        sparkle = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: updater, delegate: updater)
    }

    private static func sparkleError(_ code: SUError, underlying: NSError? = nil) -> NSError {
        NSError(
            domain: SUSparkleErrorDomain,
            code: Int(code.rawValue),
            userInfo: underlying.map { [NSUnderlyingErrorKey: $0] } ?? [:]
        )
    }

    private static func network(_ code: Int) -> NSError { NSError(domain: NSURLErrorDomain, code: code) }

    /// Holds a background download of 0.2.0 as Sparkle hands it over.
    private func holdDownload(installNow: @escaping () -> Void = {}) throws {
        let item = try #require(AppcastItems.make(version: "0.2.0", length: 1200))
        updater.updater(sparkle, willDownloadUpdate: item, with: NSMutableURLRequest())
        #expect(
            updater.updater(sparkle, willInstallUpdateOnQuit: item, immediateInstallationBlock: installNow)
        )
    }

    // MARK: - The driver

    @Test("A check the user asked for that finds nothing: checking, then up to date, and Sparkle gets its answer")
    func upToDate() {
        var acknowledged = false
        updater.showUserInitiatedUpdateCheck {}
        updater.showUpdateNotFoundWithError(Self.sparkleError(.noUpdateError)) { acknowledged = true }
        updater.dismissUpdateInstallation()
        #expect(heard.events == [.checking, .upToDate, .sessionEnded])
        #expect(acknowledged)
    }

    @Test("Cancel stops the running check once")
    func cancel() {
        var cancels = 0
        updater.showUserInitiatedUpdateCheck { cancels += 1 }
        updater.cancel()
        updater.cancel()
        #expect(cancels == 1)
    }

    @Test("A failure before the download is the check's, one during it the download's")
    func failureStage() {
        let lost = Self.network(NSURLErrorNetworkConnectionLost)
        updater.showUpdaterError(lost) {}
        updater.showDownloadInitiated {}
        updater.showUpdaterError(lost) {}
        #expect(
            heard.events == [
                .failed(UpdateFailure(.check, reason: "drakkar.run did not answer.")),
                .downloadStarted(expected: nil),
                .failed(UpdateFailure(.download, reason: "the connection was lost.")),
            ]
        )
    }

    @Test("The download tells its size when Sparkle knows it, and each piece")
    func downloadProgress() {
        updater.showDownloadInitiated {}
        updater.showDownloadDidReceiveExpectedContentLength(0)
        updater.showDownloadDidReceiveExpectedContentLength(500)
        updater.showDownloadDidReceiveData(ofLength: 120)
        #expect(heard.events == [.downloadStarted(expected: nil), .downloadSize(500), .downloaded(bytes: 120)])
    }

    // MARK: - The background download

    @Test("A background download is told as it starts and once ready; Restart now installs it once")
    func backgroundDownload() throws {
        var installs = 0
        try holdDownload { installs += 1 }
        guard case .downloadingInBackground(let offer) = heard.events.first else {
            Issue.record("expected the background download, got \(heard.events)")
            return
        }
        #expect(offer.version == "0.2.0")
        #expect(offer.size == 1200)
        #expect(heard.events == [.downloadingInBackground(offer), .ready(offer)])
        updater.restart()
        #expect(installs == 1)
    }

    @Test("A held download whose cycle ends without installing is withdrawn")
    func heldWithdrawn() throws {
        try holdDownload()
        updater.updater(sparkle, didFinishUpdateCycleFor: .updatesInBackground, error: nil)
        guard case .readyWithdrawn(let offer) = heard.events.last else {
            Issue.record("expected the download withdrawn, got \(heard.events)")
            return
        }
        #expect(offer.version == "0.2.0")
    }

    @Test("An installation Restart now started that Sparkle aborts says why")
    func heldInstallationFails() throws {
        try holdDownload()
        updater.restart()
        updater.updater(sparkle, didAbortWithError: Self.sparkleError(.signatureError))
        #expect(heard.events.last == .installFailed(.damaged))
    }

    @Test("A background download that failed is told; a background check that failed is not")
    func backgroundFailures() throws {
        updater.updater(sparkle, didAbortWithError: Self.sparkleError(.appcastError))
        #expect(heard.events.isEmpty)
        let item = try #require(AppcastItems.make(version: "0.2.0", length: 1200))
        updater.updater(sparkle, willDownloadUpdate: item, with: NSMutableURLRequest())
        updater.updater(sparkle, didAbortWithError: Self.sparkleError(.downloadError))
        #expect(heard.events.last == .failed(UpdateFailure(.download, reason: "drakkar.run did not send it.")))
    }

    // MARK: - Reasons

    @Test(
        "Why a check failed, from the network error under Sparkle's",
        arguments: [
            (NSURLErrorNotConnectedToInternet, "drakkar.run did not answer: this Mac is offline."),
            (NSURLErrorTimedOut, "drakkar.run did not answer in time."),
            (NSURLErrorCannotFindHost, "drakkar.run did not answer."),
        ]
    )
    func checkReasons(code: Int, reason: String) {
        let error = Self.sparkleError(.downloadError, underlying: Self.network(code))
        #expect(SparkleUpdater.reason(error, stage: .check) == reason)
    }

    @Test("A check with no network error under it got a list it could not read")
    func unreadableList() {
        let reason = SparkleUpdater.reason(Self.sparkleError(.appcastParseError), stage: .check)
        #expect(reason == "drakkar.run sent an update list Drakkar could not read.")
    }

    @Test("Why a download failed: offline, no space, a signature that does not match")
    func downloadReasons() {
        let cases: [(NSError, String)] = [
            (Self.network(NSURLErrorNotConnectedToInternet), "this Mac went offline."),
            (Self.network(NSURLErrorTimedOut), "drakkar.run stopped answering."),
            (NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)), "this Mac is out of disk space."),
            (Self.sparkleError(.validationError), "its signature did not match, so Drakkar did not keep it."),
        ]
        for (error, reason) in cases {
            #expect(SparkleUpdater.reason(error, stage: .download) == reason)
        }
    }

    @Test("Why an installation stopped: macOS's permission, a damaged download, else the updater's words")
    func installProblems() {
        let app = FileManager.default.temporaryDirectory.appending(path: "Drakkar.app", directoryHint: .isDirectory)
        let folder = app.deletingLastPathComponent().path(percentEncoded: false)
        func problem(_ error: NSError) -> InstallProblem { SparkleUpdater.installProblem(error, app: app) }
        let denied = NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))
        #expect(problem(Self.sparkleError(.installationError, underlying: denied)) == .noPermission(folder: folder))
        #expect(problem(Self.sparkleError(.installationCanceledError)) == .noPermission(folder: folder))
        #expect(problem(Self.sparkleError(.unarchivingError)) == .damaged)
        guard case .other = problem(Self.sparkleError(.installationError)) else {
            Issue.record("expected the updater's own words for an installation error in a writable folder")
            return
        }
    }
}

/// Appcast items made from their dictionary: Sparkle deprecates that init for apps, and its other one is private.
///
/// The protocol keeps the deprecation, an error here, inside the one that conforms.
private protocol AppcastItemMaking {
    static func item(_ dictionary: [String: Any]) -> SUAppcastItem?
}

private enum AppcastItems: AppcastItemMaking {
    @available(*, deprecated)
    static func item(_ dictionary: [String: Any]) -> SUAppcastItem? {
        SUAppcastItem(dictionary: dictionary)
    }

    static func make(version: String, length: Int) -> SUAppcastItem? {
        let maker: any AppcastItemMaking.Type = AppcastItems.self
        return maker.item([
            "title": version,
            "enclosure": [
                "url": "https://drakkar.run/Drakkar-\(version).dmg",
                "length": "\(length)",
                "sparkle:version": version,
                "sparkle:shortVersionString": version,
            ],
        ])
    }
}
