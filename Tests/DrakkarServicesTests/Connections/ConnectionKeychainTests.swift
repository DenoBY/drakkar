import Foundation
import Security
import Synchronization
import Testing

@testable import DrakkarServices

/// Security calls in memory, in the order they were made: these tests never reach the real Keychain.
private final class FakeCalls: Sendable {
    let log = Mutex<[String]>([])
    let copyStatus = Mutex<OSStatus>(errSecSuccess)
    let copyResult = Mutex<String?>("value")
    let addStatus = Mutex<OSStatus>(errSecSuccess)
    /// What each later add answers, after `addStatus` answered the first.
    let laterAddStatus = Mutex<OSStatus?>(nil)
    let updateStatus = Mutex<OSStatus>(errSecSuccess)
    let deleteStatus = Mutex<OSStatus>(errSecItemNotFound)
    let switchWorks = Mutex(true)
    /// The last query's service and account.
    let lastQuery = Mutex<(service: String?, account: String?)>((nil, nil))

    var calls: KeychainCalls {
        KeychainCalls(
            copy: { query in
                self.note(query, "copy")
                let result = self.copyResult.withLock { $0 }.map { Data($0.utf8) as CFData }
                return (self.copyStatus.withLock { $0 }, result)
            },
            add: { query in
                let isFirst = !self.log.withLock { $0 }.contains("add")
                self.note(query, "add")
                if !isFirst, let later = self.laterAddStatus.withLock({ $0 }) { return later }
                return self.addStatus.withLock { $0 }
            },
            update: { query, _ in
                self.note(query, "update")
                return self.updateStatus.withLock { $0 }
            },
            delete: { query in
                self.note(query, "delete")
                return self.deleteStatus.withLock { $0 }
            },
            setInteractionAllowed: { allowed in
                self.log.withLock { $0.append("dialogs \(allowed ? "on" : "off")") }
                return self.switchWorks.withLock { $0 }
            }
        )
    }

    private func note(_ query: [String: Any], _ name: String) {
        log.withLock { $0.append(name) }
        lastQuery.withLock {
            $0 = (query[kSecAttrService as String] as? String, query[kSecAttrAccount as String] as? String)
        }
    }

    func keychain(_ interaction: KeychainInteraction, deadline: Duration = .seconds(5)) -> SystemKeychain {
        SystemKeychain(
            service: "test.service",
            interaction: interaction,
            deadline: deadline,
            calls: calls,
            queue: DispatchQueue(label: "dev.drakkar.tests.keychain")
        )
    }
}

struct ConnectionKeychainTests {
    @Test func aReadNamesOneItemOfTheService() async throws {
        let fake = FakeCalls()
        #expect(try await fake.keychain(.allowed).value(of: "a/KEY") == "value")
        let query = fake.lastQuery.withLock { $0 }
        #expect(query.service == "test.service")
        #expect(query.account == "a/KEY")
    }

    @Test func aMissingItemIsNoValueNotAnError() async throws {
        let fake = FakeCalls()
        fake.copyStatus.withLock { $0 = errSecItemNotFound }
        #expect(try await fake.keychain(.refused).value(of: "a/KEY") == nil)
        #expect(try await !fake.keychain(.refused).contains("a/KEY"))
        #expect(try await fake.keychain(.refused).accounts().isEmpty)
    }

    @Test func aBackgroundCallTurnsDialogsOffOnlyAroundItself() async throws {
        let fake = FakeCalls()
        _ = try await fake.keychain(.refused).value(of: "a/KEY")
        #expect(fake.log.withLock { $0 } == ["dialogs off", "copy", "dialogs on"])
    }

    @Test func theCopyForUnaskedWorkTurnsDialogsOff() async throws {
        let fake = FakeCalls()
        try await fake.keychain(.allowed).refusingDialogs().remove("a/KEY")
        #expect(fake.log.withLock { $0 } == ["dialogs off", "delete", "dialogs on"])
        #expect(fake.lastQuery.withLock { $0 }.service == "test.service")
    }

    @Test func aCallAtTheAppLeavesDialogsAlone() async throws {
        let fake = FakeCalls()
        _ = try await fake.keychain(.allowed).value(of: "a/KEY")
        #expect(fake.log.withLock { $0 } == ["copy"])
    }

    @Test(arguments: [errSecAuthFailed, errSecInteractionNotAllowed])
    func wouldAskFailsWithAReasonInTheBackground(status: OSStatus) async throws {
        let fake = FakeCalls()
        fake.copyStatus.withLock { $0 = status }
        do {
            _ = try await fake.keychain(.refused).value(of: "a/KEY")
            Issue.record("Expected a failure")
        } catch {
            #expect(error == .needsPermission)
            #expect(error.description.contains("open Drakkar"))
        }
    }

    @Test func aDialogAnsweredWithNoIsNamed() async throws {
        let fake = FakeCalls()
        fake.copyStatus.withLock { $0 = errSecUserCanceled }
        await #expect(throws: KeychainError.refusedByUser) { _ = try await fake.keychain(.allowed).value(of: "a/KEY") }
        fake.copyStatus.withLock { $0 = errSecAuthFailed }
        await #expect(throws: KeychainError.refusedByUser) { _ = try await fake.keychain(.allowed).value(of: "a/KEY") }
    }

    @Test func aCallIsNotMadeWhenDialogsCannotBeTurnedOff() async throws {
        let fake = FakeCalls()
        fake.switchWorks.withLock { $0 = false }
        await #expect(throws: KeychainError.cannotRefuseDialogs) {
            _ = try await fake.keychain(.refused).value(of: "a/KEY")
        }
        #expect(!fake.log.withLock { $0 }.contains("copy"))
    }

    @Test func aCallThatHangsFailsAtTheDeadlineAnyway() async throws {
        let (released, release) = AsyncStream.makeStream(of: Void.self)
        let calls = KeychainCalls(
            copy: { _ in
                // Stands for a dialog nobody sees. A thread of its own stays blocked, as Security's would.
                let done = DispatchSemaphore(value: 0)
                Task {
                    for await _ in released {}
                    done.signal()
                }
                done.wait()
                return (errSecSuccess, nil)
            },
            add: { _ in errSecSuccess },
            update: { _, _ in errSecSuccess },
            delete: { _ in errSecSuccess },
            setInteractionAllowed: { _ in true }
        )
        let keychain = SystemKeychain(
            service: "test.service",
            interaction: .refused,
            deadline: .milliseconds(100),
            calls: calls,
            queue: DispatchQueue(label: "dev.drakkar.tests.keychain.hang")
        )

        await #expect(throws: KeychainError.noAnswer) { _ = try await keychain.value(of: "a/KEY") }
        release.finish()
    }

    @Test func aSecondSaveUpdatesTheItem() async throws {
        let fake = FakeCalls()
        fake.addStatus.withLock { $0 = errSecDuplicateItem }
        try await fake.keychain(.allowed).store("new", for: "a/KEY")
        #expect(fake.log.withLock { $0 } == ["add", "update"])
    }

    @Test func anItemOfAnotherBuildGivesWayToTheSave() async throws {
        let fake = FakeCalls()
        fake.addStatus.withLock { $0 = errSecDuplicateItem }
        fake.laterAddStatus.withLock { $0 = errSecSuccess }
        fake.updateStatus.withLock { $0 = errSecInvalidOwnerEdit }
        fake.deleteStatus.withLock { $0 = errSecSuccess }
        try await fake.keychain(.allowed).store("new", for: "a/KEY")
        #expect(fake.log.withLock { $0 } == ["add", "update", "delete", "add"])
    }

    @Test func anItemOfAnotherBuildThatStaysIsNamed() async throws {
        let fake = FakeCalls()
        fake.addStatus.withLock { $0 = errSecDuplicateItem }
        fake.updateStatus.withLock { $0 = errSecInvalidOwnerEdit }
        fake.deleteStatus.withLock { $0 = errSecInvalidOwnerEdit }
        let held = KeychainError.heldByAnotherBuild(item: "Drakkar connection a/KEY")
        await #expect(throws: held) { try await fake.keychain(.allowed).store("new", for: "a/KEY") }
        #expect(fake.log.withLock { $0 } == ["add", "update", "delete"])
        #expect(
            held.description
                == "Keychain already holds Drakkar connection a/KEY from another build of Drakkar: delete it in "
                + "Keychain Access."
        )
    }

    @Test func removingAMissingItemIsFine() async throws {
        let fake = FakeCalls()
        try await fake.keychain(.allowed).remove("a/KEY")
        #expect(fake.log.withLock { $0 } == ["delete"])
    }

    @Test func anItemOfAnotherBuildThatCantBeRemovedIsNamed() async throws {
        let fake = FakeCalls()
        fake.deleteStatus.withLock { $0 = errSecInvalidOwnerEdit }
        let held = KeychainError.heldByAnotherBuild(item: "Drakkar connection a/KEY")
        await #expect(throws: held) { try await fake.keychain(.refused).remove("a/KEY") }
    }

    @Test func aValueThatIsNotTextFails() async throws {
        let fake = FakeCalls()
        fake.copyResult.withLock { $0 = nil }
        await #expect(throws: KeychainError.notText) { _ = try await fake.keychain(.allowed).value(of: "a/KEY") }
    }

    @Test func theDeprecatedSwitchStillExistsOnThisMacOS() {
        // Turning dialogs on is the default and touches no item.
        #expect(KeychainCalls.system.setInteractionAllowed(true))
    }

    @Test func otherFailuresKeepTheSystemsWords() {
        let error = SystemKeychain.error(for: errSecNotAvailable, interaction: .refused)
        guard case .failed(let status, let message) = error else {
            Issue.record("Expected .failed")
            return
        }
        #expect(status == errSecNotAvailable)
        #expect(!message.isEmpty)
    }
}
