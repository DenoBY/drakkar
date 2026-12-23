import DrakkarModel
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("What a notice says, for its card and its banner")
struct NoticeWordsTests {
    private static let project = NoticeSource(
        project: URL(filePath: "/tmp/shop", directoryHint: .isDirectory),
        projectName: "shop"
    )

    private func notice(_ content: NoticeContent, from source: NoticeSource = .app) -> Notice {
        let now = ContinuousClock.now
        return Notice(
            id: UUID(),
            category: nil,
            source: source,
            content: content,
            count: content.weight,
            postedAt: now,
            updatedAt: now,
            lifetime: .standard
        )
    }

    private func task(_ title: String) -> BacklogNotice.Item {
        BacklogNotice.Item(task: BacklogTask(number: 1, title: title, createdAt: Date()))
    }

    @Test("A banner under the project's name says the card's title and text, joined, without that name")
    func bannerSaysTheCardsWords() {
        let told = notice(.project(.gitInitialized(branch: "main")), from: Self.project)
        #expect(told.words == NoticeWords("Initialized git in shop", "Branch main · nothing committed yet"))
        #expect(told.bannerLines.title == "shop")
        #expect(told.bannerLines.body == "Initialized git · Branch main · nothing committed yet")

        let pushed = notice(.review(.pushed(remoteBranch: "fix", localBranch: "ws-2")), from: Self.project)
        #expect(pushed.words.text == "from ws-2 · upstream set")
        #expect(pushed.bannerLines.body == "Pushed fix to origin · from ws-2 · upstream set")

        let changed = notice(.review(.changedOnDisk(path: "a.swift")), from: Self.project)
        #expect(changed.bannerLines.body == "File changed on disk — diff refreshed · nothing rolled back · a.swift")
    }

    @Test("A banner of Drakkar itself has the title and the text as its two lines")
    func bannerOfTheApp() {
        let lost = notice(.hookServer(.lost(agent: nil)))
        #expect(lost.bannerLines.title == "Drakkar lost touch with agents")
        #expect(lost.bannerLines.body == "The hook server stopped; statuses and flow checks pause.")
        #expect(notice(.hookServer(.lost(agent: .claude))).words.title == "Drakkar lost touch with claude")

        let welcome = notice(.welcome("shop is gone"))
        #expect(welcome.bannerLines.body == "Remove it from the list or open its new place")
    }

    @Test("claude can’t use Drakkar’s tools names the Claude Code version, or this Claude Code without one")
    func toolsUnreachable() {
        let versioned = notice(.hookServer(.toolsUnreachable(agent: .claude, version: "2.1.310"))).words
        #expect(versioned.title == "claude can’t use Drakkar’s tools")
        #expect(
            versioned.text
                == "Claude Code 2.1.310 stopped filling in Drakkar’s settings for its tools. "
                + "Agents can’t create or merge workspaces until Drakkar is updated."
        )
        #expect(
            notice(.hookServer(.toolsUnreachable(agent: .claude, version: nil))).words.text
                == "This Claude Code stopped filling in Drakkar’s settings for its tools. "
                + "Agents can’t create or merge workspaces until Drakkar is updated."
        )
    }

    @Test("A banner puts a command before the text and the red lines under them")
    func bannerOfCodeAndAlert() {
        let failed = SetupFailedNotice(
            workspace: "fix-login",
            path: URL(filePath: "/tmp/shop/fix-login"),
            host: HostID(rawValue: "mac"),
            command: "npm ci",
            code: 1,
            error: "npm ERR! ERESOLVE"
        )
        let told = notice(.setupFailed(failed))
        #expect(
            told.words
                == NoticeWords("Setup failed in fix-login", "exited with 1", code: "npm ci", alert: "npm ERR! ERESOLVE")
        )
        #expect(told.bannerLines.body == "npm ci exited with 1\nnpm ERR! ERESOLVE")

        let fetch = notice(.project(.fetchFailed(lines: ["Couldn’t fetch origin: no route"])), from: Self.project)
        #expect(fetch.words == NoticeWords("Fetch failed", alert: "Couldn’t fetch origin: no route"))
        #expect(fetch.bannerLines.body == "Fetch failed · Couldn’t fetch origin: no route")
    }

    @Test("A banner names where a flow was changed only when its title does not; a card leaves that to the place line")
    func flowAuthor() {
        let change = FlowNotice(
            windowID: UUID(),
            agent: .claude,
            title: "claude added a check",
            detail: "claude in shop · main",
            flow: "mine"
        )
        let told = notice(.flow([change]), from: Self.project)
        #expect(told.words.text == nil)
        #expect(told.words.author == "claude in shop · main")
        #expect(told.bannerLines.body == "claude added a check")
        #expect(notice(.flow([change])).bannerLines.body == "claude in shop · main")

        let problem = FlowNotice(
            windowID: UUID(),
            agent: .claude,
            title: "Couldn’t undo: it changed since",
            detail: "look at it again",
            flow: "mine",
            isProblem: true
        )
        #expect(notice(.flow([problem])).words == NoticeWords(problem.title, "look at it again"))
    }

    @Test("An agent's request says it waits for Allow, unless its title says all and the notice offers it")
    func agentRequest() {
        func request(isWhole: Bool) -> AgentRequestNotice {
            AgentRequestNotice(
                id: UUID(),
                subject: .flowLine(FlowLineRef(flow: "mine", line: "tabs")),
                agent: .claude,
                title: AgentRequestText(.change, "automation").title(by: .claude, of: "Morning logs"),
                place: "claude in shop · main",
                isWhole: isWhole
            )
        }
        let told = notice(.agentRequest(request(isWhole: false)), from: Self.project)
        #expect(told.words.title == "claude wants to change an automation · Morning logs")
        #expect(told.words.text == "waits for Allow" && told.words.author == "claude in shop · main")
        #expect(notice(.agentRequest(request(isWhole: true))).words.text == nil)
        let removal = AgentRequestText(.remove, "check").head(hasRows: false)
        #expect(removal.hasSuffix("It works as it is until you allow it."))
        #expect(AgentRequestText(.add, "rule").head(hasRows: true).hasSuffix("It works only after you allow it:"))
    }

    private func workspaceNotice(_ kind: WorkspaceNotice.Kind, of project: String) -> WorkspaceNotice {
        let saved = if case .agentSaved = kind { true } else { false }
        return WorkspaceNotice(
            windowID: UUID(),
            project: URL(filePath: "/tmp/\(project)", directoryHint: .isDirectory),
            agent: .claude,
            kind: kind,
            title: saved ? "Workspaces set up · \(project)" : "Workspaces of \(project) aren’t set up",
            detail: saved ? "\(project) · main" : "fix was made without setup."
        )
    }

    @Test("The name of the project a banner's title says is in no banner's text; its card keeps it")
    func projectNamedOnce() {
        let own: [(NoticeContent, String)] = [
            (.project(.gitInitialized(branch: "main")), "Initialized git · Branch main · nothing committed yet"),
            (.workspace(workspaceNotice(.agentSaved(change: UUID()), of: "shop")), "Workspaces set up"),
            (
                .workspace(workspaceNotice(.notSetUp(notCopied: []), of: "shop")),
                "Workspaces aren’t set up · fix was made without setup."
            ),
            (
                .purgeLeftover(
                    ProjectPurgeLeftover(project: "shop", outcome: "not deleted on dev-3", detail: "Its folder stayed.")
                ),
                "Not deleted on dev-3 · Its folder stayed."
            ),
        ]
        for (content, body) in own {
            let told = notice(content, from: Self.project)
            #expect(told.bannerLines.title == "shop")
            #expect(told.bannerLines.body == body)
            #expect(told.words.title.contains("shop"))
        }
    }

    @Test("A project of a folder of several repositories keeps its name in the banner titled by the folder")
    func memberProjectNamed() {
        let told = notice(.workspace(workspaceNotice(.notSetUp(notCopied: []), of: "api")), from: Self.project)
        #expect(told.bannerLines.title == "shop")
        #expect(told.bannerLines.body == "Workspaces of api aren’t set up · fix was made without setup.")
    }

    @Test("A report a line per project leaves the folder's name off the line of the folder's own repository")
    func folderLabelsNoLine() {
        let finished = GroupFinishReport(
            title: "Merge stopped in shop",
            workspace: URL(filePath: "/tmp/shop/ws-1", directoryHint: .isDirectory),
            projects: [
                GroupProjectEnd(project: "api", target: "main", state: .merged(commits: 2)),
                GroupProjectEnd(project: "shop", target: "main", state: .failed("rejected")),
            ]
        )
        let updated = ProjectsReport(
            title: "Updated 1 of 2 projects",
            lines: [
                .init(project: "shop", text: "Updated main: 3 commits", outcome: .changed),
                .init(project: "api", text: "no route", outcome: .failed),
            ]
        )
        let reports: [(NoticeContent, String)] = [
            (.review(.groupFinished(finished)), "Merge stopped · api → main · 2 commits\nrejected"),
            (.projectsReport(updated), "Updated 1 of 2 projects · Updated main: 3 commits\napi: no route"),
            (
                .project(.fetchFailed(lines: ["shop · no route", "api · timed out"])),
                "Fetch failed · no route\napi · timed out"
            ),
            (.review(.failure(title: "Not pushed", detail: "shop: no route.")), "Not pushed · no route."),
        ]
        for (content, body) in reports {
            let told = notice(content, from: Self.project)
            #expect(told.bannerLines.body == body)
            #expect([told.words.text, told.words.alert].compactMap(\.self).joined().contains("shop"))
        }

        let merged = GroupFinishReport(
            title: "Merged fix",
            workspace: finished.workspace,
            projects: [GroupProjectEnd(project: "shop", target: "main", state: .merged(commits: 1))]
        )
        #expect(
            notice(.review(.groupFinished(merged)), from: Self.project).bannerLines.body
                == "Merged fix · → main · 1 commit"
        )
    }

    @Test("A folder with a repository of its own name keeps both labels, which tell the two apart")
    func sameNamedProjectsLabelled() {
        let lines = ["shop · no route", "shop · timed out"]
        let told = notice(.project(.fetchFailed(lines: lines)), from: Self.project)
        #expect(told.bannerLines.body == "Fetch failed · shop · no route\nshop · timed out")
    }

    @Test("A deleted branch of the folder's own repository goes without the folder's name; one of api keeps api")
    func deletedBranchUnderFolder() {
        func deleted(in project: String) -> Notice {
            let ref = BranchRef(name: "fix", fullName: "refs/heads/fix", kind: .local, target: "a1", isCurrent: false)
            let key = BranchKey(project: project, ref: ref.fullName)
            let source = BranchSource(
                refs: [ref],
                remotes: [],
                merged: MergedBranches(intoHead: ["fix"], intoUpstream: [:]),
                holders: [:]
            )
            let plan = BranchDeletionPlan.make([key], sources: [project: source], order: [project])
            return notice(
                .branchesDeleted(BranchDeletionResult(plan: plan, deleted: plan.going, failures: [])),
                from: Self.project
            )
        }
        #expect(deleted(in: "shop").words.title == "Deleted shop · fix")
        #expect(deleted(in: "shop").bannerLines.body.hasPrefix("Deleted fix · "))
        #expect(deleted(in: "api").bannerLines.body.hasPrefix("Deleted api · fix · "))
    }

    @Test("A failure that names the folder leaves its name to the banner's title; one that names another keeps it")
    func failureNamingTheFolder() {
        func refused(by folder: String) -> Notice {
            notice(
                .project(
                    .failureNamingProject(
                        title: "infra not added to fix",
                        detail: "infra is not a project of \(folder).",
                        project: folder,
                        detailUnderProject: "infra is not a project of this folder."
                    )
                ),
                from: Self.project
            )
        }
        #expect(refused(by: "shop").words.text == "infra is not a project of shop.")
        #expect(
            refused(by: "shop").bannerLines.body
                == "infra not added to fix · infra is not a project of this folder."
        )
        #expect(refused(by: "api").bannerLines.body == "infra not added to fix · infra is not a project of api.")
    }

    @Test("An agent's state and its backlog changes keep the banner's own two lines")
    func bannersOfTheirOwn() {
        let source = NoticeSource(projectName: "shop", tab: UUID(), tabTitle: "main", agent: .claude)
        let state = AgentStateNotice(
            kind: .limit,
            agent: .claude,
            place: "shop · main",
            body: "Usage limit · resets at 20:20"
        )
        let limit = notice(.agent(state), from: source)
        #expect(limit.words == NoticeWords("claude hit the usage limit", "resets at 20:20"))
        #expect(limit.bannerLines.title == "shop · main")
        #expect(limit.bannerLines.body == "Usage limit · resets at 20:20")

        let added = BacklogNotice(
            change: .added,
            tabID: UUID(),
            projectRoot: URL(filePath: "/tmp/shop"),
            place: "main",
            items: [task("First"), task("Second")],
            changedAt: .now
        )
        let backlog = notice(.backlog(added), from: source)
        #expect(backlog.words == NoticeWords("Tasks added", "First, Second"))
        #expect(backlog.bannerLines.body == "Tasks added: 2 · First, Second")
    }

    @Test("A burst names the kinds folded in, each with its ×N")
    func burst() {
        let source = NoticeSource(projectName: "shop", tab: UUID(), tabTitle: "main", agent: .claude)
        let added = BacklogNotice(
            change: .added,
            tabID: UUID(),
            projectRoot: URL(filePath: "/tmp/shop"),
            place: "main",
            items: [task("First"), task("Second")],
            changedAt: .now
        )
        let members = [notice(.backlog(added), from: source), notice(.message(NoticeMessage(.done, title: "Saved")))]
        let told = notice(.burst(NoticeBurst(members: members)), from: source)
        #expect(told.words == NoticeWords("claude made changes", "Tasks added ×2 · Saved"))
    }

    @Test("A merge says what it took, what became of the workspace and the synced files it updated")
    func merged() {
        let deleted = ReviewNotice.merged(
            name: "ws-2",
            target: "main",
            commits: 2,
            files: 1,
            workspaceDeleted: true,
            stash: "0123456789",
            agentFiles: 3
        )
        #expect(
            notice(.review(deleted)).words
                == NoticeWords(
                    "Merged ws-2 into main",
                    "2 commits, 1 file · workspace deleted · your changes stay in stash 0123456 "
                        + "· synced files updated: 3"
                )
        )
        let later = ReviewNotice.merged(
            name: "ws-2",
            target: "main",
            commits: 1,
            files: 2,
            workspaceDeleted: false,
            stash: nil,
            deletesAfterTurn: true
        )
        #expect(later.mergedText() == "1 commit, 2 files · deleted when claude’s turn ends")
        #expect(later.mergedText(removedSince: true) == "1 commit, 2 files · workspace deleted")
        #expect(later.mergedText(removedSince: false) == "1 commit, 2 files")
        #expect(ReviewNotice.changedOnDisk(path: "a.swift").mergedText() == nil)
    }
}
