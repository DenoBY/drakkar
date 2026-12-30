#if DEBUG
    import DrakkarLink
    import DrakkarModel
    import DrakkarProtocol
    import DrakkarRelayStandIns
    import DrakkarTestSupport
    import Foundation
    import Testing

    @testable import DrakkarHost

    @Suite(.hangGuard)
    struct EnginePushesTests {
        private struct Stand {
            static let everything = PushSettings(needsMe: true, done: true, automation: true, onlyAway: true)

            let pane = "pane-1"
            let session = "s-1"
            let device: DeviceStand
            let network: FakeRelayNetwork
            let source = FakeAskSource()
            let clock = HandClock()
            let platform: RecordingPlatform
            let host: InProcessHost
            let peer: HostEngine.Peer

            init(
                role: HostEngine.Role = .server,
                settings: PushSettings? = everything,
                folder: URL? = nil,
                device: DeviceStand? = nil
            ) async throws {
                let device = try device ?? DeviceStand()
                self.device = device
                network = FakeRelayNetwork(device)
                platform = RecordingPlatform(relay: network)
                var seams = DeviceLinkSeams()
                seams.address = RelayAddress(host: FakeRelay.address)
                seams.now = { [clock] in clock.now }
                seams.pause = { [clock] in try? await clock.sleep(for: $0) }
                host = InProcessHost(
                    role: role,
                    platform: platform,
                    storage: folder.map { .inFolder($0, log: .silent) } ?? .inMemory,
                    agent: .fake.beside(FakeHostAdapter(asks: source)),
                    liveSessions: { AsyncStream { _ in } },
                    devices: DeviceParts(pairs: FakeDevicePairs([device.pair]), proxy: { nil }),
                    deviceSeams: seams
                )
                peer = .device(device.pair.device)
                let relay = try #require(network.relay(of: device))
                #expect(await eventually { relay.memberCount == 1 })
                #expect(await eventually { source.answerable.last == true })
                if let settings { _ = try await host.client(as: peer).call(.pushSettings, settings) }
                await hook(.sessionStarted)
                await pass(.seconds(30))
            }

            var relay: FakeRelay {
                get throws { try #require(network.relay(of: device)) }
            }

            func hook(_ moment: AgentUnderTest.Moment) async {
                _ = await host.engine.receiveHook(AgentUnderTest.fake.request(moment, session: session, pane: pane))
            }

            func pass(_ time: Duration) async {
                // Moved before the engine's timer sleeps, the clock would have it sleep past its moment.
                #expect(
                    await eventually {
                        let isTimed = await host.engine.isolated { $0.pushes.desk.next != nil }
                        return clock.sleeping == (isTimed ? 1 : 0)
                    }
                )
                clock.advance(by: time)
                #expect(
                    await eventually {
                        await host.engine.isolated { [now = clock.now] in $0.pushes.desk.next.map { $0 > now } ?? true }
                    }
                )
            }

            func ask(
                _ content: PendingAsk.Content,
                offers: [PendingAskAnswer.Kind] = [.allow, .deny]
            ) async -> PendingAsk {
                let ask = PendingAsk(
                    agent: .fake,
                    seat: AgentSeat(pane: pane, session: session),
                    receivedAt: Date(timeIntervalSince1970: 1_700_000_000),
                    content: content,
                    offers: offers
                )
                source.tell(ask, to: FakeAskDelivery())
                #expect(
                    await eventually {
                        await host.engine.isolated { $0.pushes.desk.items[PushNews.key(ofAsk: ask.id)] != nil }
                    }
                )
                return ask
            }

            func command(_ text: String, purpose: String? = nil) async -> PendingAsk {
                let command = PendingAsk.Subject.command(PendingAsk.Text(text))
                return await ask(
                    .permission(PendingAsk.Permission(tool: "Shell", purpose: purpose, subject: command))
                )
            }

            func opened(_ push: FakeRelay.Push) throws -> PushMessage {
                let text = try PushSeal(room: device.pair.room).open(
                    push.body.sealed,
                    from: device.pair.identity.publicKeys.link,
                    with: device.push
                )
                #expect(text.count <= PushSeal.mostBytes)
                return try JSONDecoder().decode(PushMessage.self, from: Data(text))
            }

            func news(_ index: Int = 0) async throws -> PushNews {
                let relay = try relay
                #expect(await eventually { relay.pushes.count > index })
                guard case .news(let news) = try opened(try #require(relay.pushes.dropFirst(index).first)).content
                else {
                    throw CocoaError(.coderReadCorrupt)
                }
                return news
            }

            var sent: [String] {
                get async {
                    await host.engine.isolated { $0.pushes.desk.devices[device.pair.device]?.sent.keys.sorted() ?? [] }
                }
            }

            func passSettling() async { await pass(.seconds(2)) }
        }

        @Test func aQuestionReachesTheDeviceSealed() async throws {
            let stand = try await Stand()
            stand.host.engine.places.place(
                AgentPlacement(
                    agentID: stand.pane,
                    workspace: AgentWorkspace(project: "/shop", folder: "/trees/checkout-totals", id: "w")
                )
            )
            let ask = await stand.command("npm test\nnpm run lint", purpose: "Check the cart")
            await stand.passSettling()
            let news = try await stand.news()
            #expect(news.key == "ask:\(ask.id.uuidString.lowercased())")
            #expect(news.kind == .ask && news.place == "checkout-totals" && news.agent == .fake)
            #expect(news.project == "shop")
            #expect(news.headline == "Run a command?" && news.purpose == "Check the cart")
            #expect(news.detail == "npm test\nnpm run lint" && news.lines == 2 && news.isWhole)
            #expect(news.ask == PushNews.Ask(id: ask.id, offers: [.allow, .deny], subject: .command))
            #expect(news.target == .agent(stand.pane))
            let push = try #require(try stand.relay.pushes.first)
            let host = stand.host.identity.hostId
            let collapse = CollapseID(of: news.key, host: host, cryptography: SwiftCryptography())
            #expect(push.body.act == .show(lifetime: .seconds(43200), collapse: collapse))
            #expect(try stand.opened(push).host == host)
        }

        @Test func aCommandGoesToTheCharacterWhateverTheNames() async throws {
            let stand = try await Stand()
            let long = String(repeating: "очень-длинное-имя-", count: 100)
            stand.host.engine.places.place(
                AgentPlacement(
                    agentID: stand.pane,
                    workspace: AgentWorkspace(project: "/shop", folder: "/trees/\(long)", id: "w", projectName: long)
                )
            )
            let command = "git commit -m '**Fix** _it_ [cart](https://a.b/c)' && echo `date`\n\n\n# end"
            let purpose = "Commit the **fix**"
            _ = await stand.command(command, purpose: purpose)
            await stand.passSettling()
            let news = try await stand.news()
            #expect(news.detail == command && news.purpose == purpose && news.isWhole && news.isPlain == nil)
            #expect(news.place?.count == 64 && news.project?.count == 64)
        }

        @Test func aPlanAndQuestionsGoWithoutMarkdown() async throws {
            let stand = try await Stand()
            let text = PendingAsk.Text("# Plan\n\n- **Look** at `Cart.swift`")
            _ = await stand.ask(.plan(text), offers: [.startPlan, .changePlan])
            await stand.passSettling()
            let plan = try await stand.news()
            #expect(
                plan.detail == "Plan\n\nLook at Cart.swift"
                    && plan.headline == "\(AgentKind.fake.displayName) has a plan"
            )
            let question = PendingAsk.Question(text: "Use **vat** per `line`?", options: [])
            _ = await stand.ask(.questions([question]), offers: [.replies])
            await stand.passSettling()
            #expect(try await stand.news(1).detail == "Use vat per line?")
        }

        @Test func theAnswerGoesWithoutMarkdownAndNamesItsProject() async throws {
            let stand = try await Stand()
            stand.host.engine.places.place(
                AgentPlacement(agentID: stand.pane, workspace: AgentWorkspace(project: "/shop", folder: "/shop"))
            )
            let address = "https://claude.ai/artifact/" + String(repeating: "u", count: 1200)
            let answer = AgentEvent(
                agent: .fake,
                paneID: stand.pane,
                sessionID: stand.session,
                kind: .turnEnded(lastMessage: "**Done**, see [draft](\(address)). `__init__` stays.", work: nil)
            )
            var turn = AgentTurn()
            turn.status = .done
            let outcome = AgentNotices.outcome(
                of: .notice(.done),
                agent: (stand.pane, .fake),
                turn: turn,
                event: answer,
                at: Date()
            )
            await stand.host.engine.post(try #require(outcome.posted.first))
            await stand.passSettling()
            let news = try await stand.news()
            #expect(news.detail == "Done, see draft. __init__ stays." && news.isWhole && news.isPlain == true)
            #expect(news.inPlainText == news)
            #expect(news.place == "shop" && news.project == "shop")
        }

        @Test func theQuestionAndItsNoticeGoAsOne() async throws {
            let stand = try await Stand()
            await stand.hook(.asksUser)
            let ask = await stand.command("ls")
            #expect(await stand.host.engine.isolated { $0.notices.stands(subject: "agent:pane-1") })
            await stand.passSettling()
            #expect(try await stand.news().ask?.id == ask.id)
            await stand.pass(.seconds(60))
            #expect(try stand.relay.pushes.count == 1)
        }

        @Test func aQuestionOnlyTheTerminalTakesGoesWithoutAnswers() async throws {
            let stand = try await Stand()
            await stand.hook(.asksUser)
            await stand.passSettling()
            let news = try await stand.news()
            #expect(news.kind == .needsYou && news.ask == nil && news.target == .agent(stand.pane))
        }

        @Test func aQuestionReturnedToTheTerminalGoesWithoutAnswers() async throws {
            let stand = try await Stand()
            await stand.hook(.asksUser)
            let ask = await stand.command("ls")
            let window = try await stand.host.client(as: .socket)
            _ = try await window.call(.pushUserSeen, UserSeenParams(.zero))
            await stand.passSettling()
            _ = try await window.call(.agentReturnAsk, PendingAskParams(id: ask.id))
            await stand.pass(.seconds(100))
            #expect(try stand.relay.pushes.isEmpty)
            await stand.pass(.seconds(20))
            #expect(try await stand.news().kind == .needsYou)
        }

        @Test func anAnsweredQuestionIsTakenBack() async throws {
            let stand = try await Stand()
            let ask = await stand.command("ls")
            await stand.passSettling()
            _ = try await stand.news()
            let phone = try await stand.host.client(as: stand.peer)
            #expect(await eventually { await stand.sent == [PushNews.key(ofAsk: ask.id)] })
            _ = try await phone.call(.agentAnswerAsk, PendingAskAnswerParams(id: ask.id, answer: .allow))
            await stand.pass(.seconds(5))
            let relay = try stand.relay
            #expect(await eventually { relay.pushes.count == 2 })
            let last = try #require(relay.pushes.last)
            #expect(last.body.act == .withdraw)
            #expect(try stand.opened(last).content == .over([PushNews.key(ofAsk: ask.id)]))
        }

        @Test func withoutSettingsNothingGoes() async throws {
            let stand = try await Stand(settings: nil)
            await stand.hook(.asksUser)
            _ = await stand.command("ls")
            await stand.host.engine.post(HostNotice(at: Timestamp(Date()), kind: .automation, subject: "inbox:1"))
            await stand.pass(.seconds(3600))
            #expect(try stand.relay.pushes.isEmpty)
        }

        @Test func whatADeviceIsToldFitsAndIsNotLogged() async throws {
            let stand = try await Stand()
            let secret = "export TOKEN=жёлтый-🔑 && "
            _ = await stand.command(String(repeating: secret, count: 4000), purpose: String(repeating: "ю", count: 900))
            await stand.passSettling()
            let news = try await stand.news()
            #expect(!news.isWhole && news.detail?.hasPrefix("export TOKEN=жёлтый-🔑") == true)
            try stand.relay.pushes.forEach { try stand.relay.answer($0, .refused) }
            #expect(await eventually { stand.platform.records.contains { $0.detail == "refused" } })
            for record in stand.platform.records {
                #expect(!record.message.contains("TOKEN") && record.detail?.contains("TOKEN") != true)
                #expect(!record.message.contains("ask:") && record.detail?.contains("ask:") != true)
            }
        }

        @Test func editsAreNamedAndNeverWhole() async throws {
            let stand = try await Stand()
            let edits = PendingAsk.Edits(
                ["/shop/Sources/Cart.swift", "/shop/README.md"].map {
                    FileEdit(id: $0, path: $0, hunks: [], additions: 1, deletions: 0)
                }
            )
            _ = await stand.ask(.permission(PendingAsk.Permission(tool: "Edit", subject: .edits(edits))))
            await stand.passSettling()
            let news = try await stand.news()
            #expect(news.detail == "Cart.swift\nREADME.md" && !news.isWhole && news.ask?.subject == .edits)
        }

        @Test func aLimitSaysWhenItStartsOver() async throws {
            let stand = try await Stand()
            let resets = Date().addingTimeInterval(3 * 3600)
            await stand.hook(.prompt("go"))
            let isKnown = await stand.host.engine.isolated { [pane = stand.pane] engine in
                engine.turns.update(pane) { $0.turn.status = .limit(resetsAt: resets) } != nil
            }
            #expect(isKnown)
            let limit = HostNotice(
                at: Timestamp(Date()),
                kind: .limit,
                subject: HostNotice.subject(ofAgent: stand.pane),
                agent: .fake,
                agentID: stand.pane
            )
            await stand.host.engine.post(limit)
            await stand.passSettling()
            #expect(
                try await stand.news().headline == "Usage limit · resets at \(UsageText.resetTime(resets, now: Date()))"
            )
        }

        @Test func aFailureAndALimitWithoutATimeAreInTheMacsWords() {
            func news(_ kind: HostNotice.Kind, _ body: String?) -> PushNews? {
                let notice = HostNotice(at: Timestamp(rawValue: 1), kind: kind, subject: "agent:p", body: body)
                return PushDesk.Item(notice, of: .server, date: notice.at, at: nil).map {
                    PushNews($0, named: PushNews.Names(), limitReset: nil)
                }
            }
            #expect(news(.limit, nil)?.headline == "Usage limit")
            #expect(news(.failed, "server_error")?.detail == "server error")
            #expect(news(.failed, "unknown")?.detail == nil && news(.failed, nil)?.headline == nil)
        }

        @Test func aLostSignInGoesInsteadOfTheFailure() async throws {
            let stand = try await Stand()
            let now = Timestamp(Date())
            let failed = HostNotice(at: now, kind: .failed, subject: "agent:p", agent: .claude, agentID: "p")
            let signIn = HostNotice(
                at: now,
                kind: .machine,
                subject: "machine:claudeLogin",
                agent: .claude,
                trouble: .agentLogin
            )
            await stand.host.engine.post(failed)
            await stand.host.engine.post(signIn)
            await stand.host.engine.post(
                HostNotice(at: now, kind: .machine, subject: "machine:diskSpace", trouble: .diskSpace)
            )
            await stand.passSettling()
            let news = try await stand.news()
            #expect(news.kind == .signIn && news.target == .machine)
            await stand.host.engine.dismissNotice(subject: "machine:claudeLogin")
            await stand.pass(.seconds(60))
            #expect(try stand.relay.pushes.filter { $0.body.act != .withdraw }.count == 1)
        }

        @Test func aMacsOwnSignInIsItsWindows() async throws {
            let stand = try await Stand(role: .userMac)
            await stand.host.engine.post(
                HostNotice(at: Timestamp(Date()), kind: .machine, subject: "machine:claudeLogin", trouble: .agentLogin)
            )
            await stand.pass(.seconds(3600))
            #expect(try stand.relay.pushes.isEmpty)
        }

        @Test func anAutomationsReportNamesItAndLeadsToIt() async throws {
            let stand = try await Stand()
            let item = UUID()
            await stand.host.engine.post(
                HostNotice(
                    at: Timestamp(Date()),
                    kind: .automation,
                    subject: HostNotice.subject(ofInboxItem: item),
                    folder: "/work/shop",
                    title: "Morning report",
                    body: "3 pull requests",
                    inboxItem: item
                )
            )
            await stand.passSettling()
            let news = try await stand.news()
            #expect(news.kind == .automation && news.place == "Morning report" && news.detail == "3 pull requests")
            #expect(news.project == "shop")
            #expect(news.target == .inbox(item) && news.isWhole)
        }

        @Test func aSetupThatWaitsGoesAndLeadsToItsWorkspace() async throws {
            let stand = try await Stand()
            let project = ProjectID()
            let id = UUID()
            func setup(_ state: WorkspaceSetup.State) -> SetupOfWorkspace {
                SetupOfWorkspace(project: project, id: id, setup: WorkspaceSetup(state))
            }
            let waiting = setup(.waitsForApproval)
            for told in [setup(.preparing), waiting, waiting] {
                await stand.host.engine.publish(.setup(told), key: id.uuidString)
            }
            await stand.passSettling()
            let news = try await stand.news()
            #expect(news.kind == .setup && news.target == .setup(waiting.address))
            let relay = try stand.relay
            #expect(await eventually { await !stand.sent.isEmpty })
            await stand.host.engine.publish(.setup(setup(.running)), key: id.uuidString)
            await stand.pass(.seconds(5))
            #expect(await eventually { relay.pushes.count == 2 })
        }

        @Test func whatTheDeviceShowedIsToldToTheWindowsAlone() async throws {
            let stand = try await Stand()
            let window = try await stand.host.client(as: .socket)
            let phone = try await stand.host.client(as: stand.peer)
            var told = await window.events([.notices]).makeAsyncIterator()
            var heard = await phone.events([.notices]).makeAsyncIterator()
            _ = (try await told.next(), try await heard.next())
            await stand.hook(.asksUser)
            _ = await stand.command("ls")
            await stand.passSettling()
            _ = try await stand.news()
            let relay = try stand.relay
            relay.answer(try #require(relay.pushes.first), .shown)

            guard case .event(let posted) = try await told.next(), case .notice(.posted(let notice)) = posted.body,
                case .event(let shown) = try await told.next()
            else {
                Issue.record("not told")
                return
            }
            #expect(shown.body == .noticeShown(NoticeShown(id: notice.id)))
            await stand.host.engine.post(HostNotice(at: Timestamp(Date()), kind: .automation, subject: "inbox:1"))
            for kind in [HostNotice.Kind.needsYou, .automation] {
                guard case .event(let event) = try await heard.next(), case .notice(.posted(let notice)) = event.body
                else {
                    Issue.record("not told")
                    return
                }
                #expect(notice.kind == kind)
            }
        }

        // MARK: - Rights

        @Test func onlyADeviceSaysWhatItWantsToHear() async throws {
            let host = InProcessHost(role: .server)
            for peer in [HostEngine.Peer.window, .socket, .responder] {
                let client = try await host.client(as: peer)
                await #expect(throws: HostError.unauthorized) {
                    _ = try await client.call(.pushSettings, Stand.everything)
                }
            }
        }

        @Test func aDeviceDoesNotSpeakForTheUserAtTheMac() async throws {
            let stand = try await Stand()
            for peer in [stand.peer, .responder] {
                let client = try await stand.host.client(as: peer)
                await #expect(throws: HostError.unauthorized) {
                    _ = try await client.call(.pushUserSeen, UserSeenParams(.zero))
                }
            }
            for peer in [HostEngine.Peer.window, .socket] {
                _ = try await stand.host.client(as: peer).call(.pushUserSeen, UserSeenParams(.zero))
            }
        }

        // MARK: - What is kept

        @Test func aRestartRingsForNothingTwice() async throws {
            let folder = try TempFolder()
            let device = try DeviceStand()
            let stand = try await Stand(folder: folder.url, device: device)
            await stand.hook(.asksUser)
            await stand.passSettling()
            _ = try await stand.news()
            #expect(await eventually { await !stand.sent.isEmpty })
            await stand.host.engine.stop()
            let file = folder.url.appending(path: PushesFile.name)
            let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
            #expect(mode == 0o600)

            let again = try await Stand(settings: nil, folder: folder.url, device: device)
            await again.pass(.seconds(3600))
            #expect(try again.relay.pushes.isEmpty)
            await again.host.engine.post(HostNotice(at: Timestamp(Date()), kind: .automation, subject: "inbox:1"))
            await again.passSettling()
            #expect(try await again.news().kind == .automation)
        }
    }
#endif
