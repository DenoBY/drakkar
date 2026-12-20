import DrakkarCore
import Testing

@testable import DrakkarState

@MainActor
@Suite("The update a Drakkar older than its data asks for")
struct UpdateRequiredTests {
    private static let offer = UpdateOffer(
        version: "0.2.0",
        notes: ReleaseNotes(groups: [.init(heading: "Fixed", lines: ["One"])]),
        size: 141_400_000
    )

    @Test("Update starts the updater with no daily check and checks; nothing newer, and Check again checks again")
    func nothingNewer() {
        let updater = FakeUpdater()
        let required = UpdateRequired(updater: updater, currentVersion: "0.1.0")
        #expect(required.phase == .idle)
        #expect(updater.started == nil)
        required.update()
        #expect(updater.started == false)
        #expect(updater.checks == 1)
        #expect(required.phase == .checking)
        updater.tell(.upToDate)
        #expect(required.phase == .upToDate)
        required.update()
        #expect(updater.checks == 2)
    }

    @Test("The update found downloads at once, and Restart restarts into it once ready")
    func found() {
        let updater = FakeUpdater()
        let required = UpdateRequired(updater: updater, currentVersion: "0.1.0")
        required.update()
        required.restart()
        #expect(updater.restarts == 0)
        updater.tell(.checking, .found(Self.offer, downloaded: false, userAsked: true))
        #expect(updater.choices == [.install])
        updater.tell(.downloadStarted(expected: 141_400_000), .downloaded(bytes: 76_200_000))
        let progress = UpdateProgress(received: 76_200_000, expected: 141_400_000)
        #expect(required.phase == .downloading(Self.offer, progress))
        updater.tell(.ready(Self.offer))
        #expect(required.phase == .ready(Self.offer))
        required.restart()
        #expect(updater.restarts == 1)
    }

    @Test("A downloaded update waits for Restart")
    func downloadedAlready() {
        let updater = FakeUpdater()
        let required = UpdateRequired(updater: updater, currentVersion: "0.1.0")
        required.update()
        updater.tell(.found(Self.offer, downloaded: true, userAsked: true))
        #expect(required.phase == .ready(Self.offer))
        #expect(updater.choices.isEmpty)
    }

    @Test("A check, a download or an installation that failed says why, and Retry checks again")
    func failures() {
        let updater = FakeUpdater()
        let required = UpdateRequired(updater: updater, currentVersion: "0.1.0")
        required.update()
        updater.tell(.failed(UpdateFailure(.check, reason: "drakkar.run did not answer.")))
        #expect(required.phase == .checkFailed(reason: "drakkar.run did not answer."))
        required.update()
        updater.tell(.found(Self.offer, downloaded: false, userAsked: true))
        updater.tell(.failed(UpdateFailure(.download, reason: "the connection was lost.")))
        let sentence = "The download stopped: the connection was lost."
        let progress = UpdateProgress(received: 0, expected: 141_400_000)
        #expect(required.phase == .downloadFailed(Self.offer, reason: sentence, progress: progress))
        required.update()
        updater.tell(.found(Self.offer, downloaded: true, userAsked: true), .installFailed(.damaged))
        #expect(required.phase == .installFailed(Self.offer, .damaged))
        #expect(updater.checks == 3)
    }
}
