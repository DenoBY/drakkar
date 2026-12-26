import DrakkarModel
import DrakkarProtocol
import DrakkarRemote
import DrakkarState
import Foundation
import Testing

@testable import DrakkarMachineLink

@MainActor
struct ServerMachineAreasTests {
    private static let key = GitAccessStatus(
        key: GitAccessKey(publicKey: "ssh-ed25519 AAAA dev-1"),
        identity: GitIdentity(name: "Ann", email: "ann@example.com"),
        remote: nil
    )

    @Test func aRefusedOriginIsATroubleUntilItsHostingIsReached() {
        let git = ServerGitAccess()
        git.read(Self.key, of: "dev-1")
        git.notePlaced(
            [
                (origin: "git@github.com:o/app.git", access: .denied(message: "Permission denied")),
                (origin: "git@gitlab.com:o/lib.git", access: .unreachable(message: "timed out")),
            ],
            of: "dev-1"
        )
        var detail = MachineDetail()
        git.fill(&detail, of: "dev-1")
        #expect(git.deniesAnOrigin("dev-1"))
        #expect(detail.git == GitFacts(refused: ["github.com", "gitlab.com"], unreachableOrigin: "github.com:o/app"))
        #expect(detail.commits == "Ann · ann@example.com")

        git.noteAccess("dev-1", "github.com", .fetchAndPush)
        git.fill(&detail, of: "dev-1")
        #expect(!git.deniesAnOrigin("dev-1"))
        #expect(detail.git == GitFacts(refused: ["gitlab.com"]))
    }

    @Test func gitAccessFollowsARenameAndIsForgotten() {
        let git = ServerGitAccess()
        #expect(!git.noteIdentity(GitIdentity(name: "Bo", email: "bo@example.com"), of: "dev-1"))
        git.read(Self.key, of: "dev-1")
        git.noteAccess("dev-1", "github.com", .denied("no"))
        git.renamed("dev-1", to: "prod")
        #expect(!git.hasKey("dev-1"))
        #expect(git.hasKey("prod"))
        #expect(git.accessChecked(of: "prod") == ["github.com": .denied("no")])
        #expect(git.noteIdentity(GitIdentity(name: "Bo", email: "bo@example.com"), of: "prod"))
        var detail = MachineDetail()
        git.fill(&detail, of: "prod")
        #expect(detail.commits == "Bo · bo@example.com")

        git.forget("prod")
        #expect(!git.hasKey("prod"))
        #expect(git.accessChecked(of: "prod").isEmpty)
    }

    private static func notice(_ trouble: MachineTrouble?, at seconds: Int64 = 0) -> HostNotice {
        HostNotice(at: Timestamp(rawValue: seconds * 1000), kind: .machine, subject: "m", trouble: trouble)
    }

    @Test func troublesFollowTheNoticesPostedDismissedAndReadAnew() {
        let troubles = TroubleNotices()
        let disk = Self.notice(.diskSpace)
        let login = Self.notice(.agentLogin, at: 60)
        let done = HostNotice(at: Timestamp(rawValue: 0), kind: .done, subject: "a", trouble: .gitAccess)
        let standing = troubles.changed(of: "dev-1", posted: [disk, login, done], dismissed: [])
        #expect(standing == [.diskSpace, .agentLogin])
        #expect(troubles.signedOut("dev-1", .claude) == login.at.date)
        #expect(troubles.signedOutNow("dev-1") == [.claude])
        #expect(troubles.changed(of: "dev-1", posted: [], dismissed: [login]) == [.diskSpace])
        #expect(troubles.signedOutNow("dev-1").isEmpty)

        #expect(troubles.read([Self.notice(.gitAccess)], of: "dev-1") == [.gitAccess])
        troubles.renamed("dev-1", to: "prod")
        #expect(troubles.signedOut("prod", .claude) == login.at.date)
        #expect(troubles.changed(of: "prod", posted: [], dismissed: []) == [.gitAccess])
        troubles.forget("prod")
        #expect(troubles.signedOut("prod", .claude) == nil)
        #expect(troubles.changed(of: "prod", posted: [], dismissed: []).isEmpty)
    }

    @Test("Signing in ends the lost sign-in of that agent alone, and names its notices for the host to dismiss")
    func signingInEndsTheTrouble() {
        let troubles = TroubleNotices()
        let lost = [AgentKind.claude, .codex].map { agent in
            HostNotice(at: Timestamp(rawValue: 0), kind: .machine, subject: "m", agent: agent, trouble: .agentLogin)
        }
        _ = troubles.changed(of: "dev-1", posted: lost + [Self.notice(.diskSpace)], dismissed: [])
        #expect(troubles.signedIn("dev-1", .codex) == [lost[1].id])
        #expect(troubles.signedOutNow("dev-1") == [.claude])
        #expect(troubles.troubles(of: "dev-1") == [.agentLogin, .diskSpace])
        #expect(troubles.signedIn("dev-1", .codex).isEmpty)
    }

    @Test func anUpdateNamesTheVersionTheHostRanAsItBegan() {
        let updates = HostUpdateBanners(activities: nil, build: "0.2.0 (1900)")
        #expect(updates.update(of: "dev-1", hostBuild: nil) == HostUpdate(from: "", to: "0.2.0"))
        updates.began(of: "dev-1", hostBuild: "0.1.0 (1842)")
        updates.began(of: "dev-1", hostBuild: "0.1.5 (1850)")
        #expect(updates.update(of: "dev-1", hostBuild: nil) == HostUpdate(from: "0.1.0", to: "0.2.0"))
        updates.renamed("dev-1", to: "prod")
        #expect(updates.update(of: "prod", hostBuild: nil) == HostUpdate(from: "0.1.0", to: "0.2.0"))
        updates.cameOnline("prod")
        #expect(updates.update(of: "prod", hostBuild: "0.2.0 (1900)") == HostUpdate(from: "0.2.0", to: "0.2.0"))
    }

    @Test func aLinkForgottenTellsItsLossAnewOnlyAfterItAnswersAgain() {
        var told: [MachineNotice] = []
        let news = LinkNews { told.append($0) }
        let lost = Date()
        let online = MachineMappingTests.online
        news.tell(of: "dev-1", from: nil, to: online)
        news.renamed("dev-1", to: "prod")
        news.tell(of: "prod", from: online, to: .offline(since: lost))
        #expect(told == [.linkLost(machine: "prod", reconnecting: true)])
        news.forget("prod")
        news.tell(of: "prod", from: nil, to: .offline(since: lost))
        #expect(told.count == 1)
    }
}
