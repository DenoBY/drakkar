import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

/// A language server a rename can ask.
struct ReferenceServer {
    /// Where its session comes from.
    enum Source {
        case running(any LanguageServerSession)
        /// Not running yet: it starts with the question, which needs the file's first line.
        case cold(firstLine: String)
        /// Not running, and no request may start it: it crashed too often, or its restart waits out a pause.
        case heldBack
    }

    /// Short name: `pyright`.
    var name: String
    var source: Source
}

/// Whom a rename can ask about its references.
enum ReferenceServers {
    /// Nobody, and the words that say why under the form's box.
    case unavailable(String)
    case servers([ReferenceServer])
}

/// A server's edit for a rename, and what the server knew when it was asked.
struct ReferenceEdit {
    var edit: WorkspaceEdit
    var askedAt: Date
    /// The text each open tab sent the server, by tab.
    var sent: [UUID: String]
    var encoding: PositionEncoding
}

/// How a server's question about a rename ended.
enum ReferenceAnswer {
    case edit(ReferenceEdit)
    /// It started and has no filter for what is renamed.
    case cannot
    case notStarted
    /// It failed or refused to answer before the time was up.
    case failed
}

/// A server asked about a rename, as it stood when the wait ended.
struct AskedServer {
    var name: String
    var session: (any LanguageServerSession)?
    /// `nil` when the time ran out.
    var answer: ReferenceAnswer?

    var edit: ReferenceEdit? {
        if case .edit(let edit) = answer { edit } else { nil }
    }

    /// Why it has no part in the outcome.
    var note: String? {
        switch answer {
        case nil: "\(name) did not answer in 5 s"
        case .edit: nil
        case .cannot: FileLanguageServers.cannotUpdate(name)
        case .notStarted: "\(name) did not start"
        case .failed: "\(name) did not answer"
        }
    }
}

/// One server's question while it runs; the wait takes what it has so far when the time is up.
private final class ServerQuestion {
    let server: ReferenceServer
    var session: (any LanguageServerSession)?
    var answer: ReferenceAnswer?

    init(_ server: ReferenceServer) {
        self.server = server
    }
}

/// The language servers' part of a rename: whom to ask about its references, their answers within the time, and
/// the moved tabs on their servers.
extension FileLanguageServers {
    /// The longest a rename waits for its servers, a start included.
    static let referencesBudget = Duration.seconds(5)
    /// How long the wait runs before the form says `Updating references…`; a quick answer shows nothing.
    static let updatingReferencesDelay = Duration.milliseconds(300)
    /// How often a server still indexing is looked at again: it answers incompletely until it is ready.
    static let readinessCheck = Duration.milliseconds(50)
    static let serversNotStarted = "Language servers are not started for this project"

    static func cannotUpdate(_ name: String) -> String {
        "\(name) cannot update references on rename"
    }

    // MARK: - Whom to ask

    /// Finds whom a rename can ask, before any server starts.
    ///
    /// A file's own server is asked, which starts if it does not run. A folder has no server of its own: the
    /// running servers of the copy's tabs are asked, and none starts. What a server that still has to start can
    /// do is known only after the start.
    func referenceServers(of plan: RenamePlan) async -> ReferenceServers {
        guard serversAllowed else { return .unavailable(Self.serversNotStarted) }
        if plan.isFolder { return await referenceServers(ofFolder: plan) }
        let firstLine = await firstLine(of: plan)
        let availability = await servers.availability(forFile: plan.oldPath, in: plan.serverCopy, firstLine: firstLine)
        guard case .available(let language, let executable) = availability else {
            return .unavailable("No language server for this file")
        }
        let name = nameServer(executable, of: language)
        guard
            let session = await servers.runningSession(
                forFile: plan.oldPath,
                in: plan.serverCopy,
                firstLine: firstLine
            )
        else {
            let language = await servers.language(forFile: plan.oldPath, firstLine: firstLine)
            let source: ReferenceServer.Source =
                isHeldBack(language, of: plan) ? .heldBack : .cold(firstLine: firstLine)
            return .servers([ReferenceServer(name: name, source: source)])
        }
        guard await Self.wantsQuestion(session, about: plan) else { return .unavailable(Self.cannotUpdate(name)) }
        return .servers([ReferenceServer(name: name, source: .running(session))])
    }

    /// Whether a tab of the copy shows that no request may start the server of `language` over what is renamed:
    /// only the user's click on the status starts one that crashed too often, and no request cuts a restart's
    /// pause short.
    private func isHeldBack(_ language: String?, of plan: RenamePlan) -> Bool {
        tabs.contains { document in
            guard document.copy == plan.copy, let key = document.languageServer.current?.key, key.language == language,
                PathKey.isStrictlyInside(plan.oldPath, key.root)
            else { return false }
            if case .crashedRepeatedly = document.languageServer.status { return true }
            return serverRestarts[key] != nil
        }
    }

    private func referenceServers(ofFolder plan: RenamePlan) async -> ReferenceServers {
        let running = await runningTabServers(in: plan.copy)
        guard !running.isEmpty else { return .unavailable("No running language server for this folder") }
        var able: [ReferenceServer] = []
        for server in running where await Self.wantsQuestion(server.session, about: plan) {
            able.append(ReferenceServer(name: server.name, source: .running(server.session)))
        }
        guard able.isEmpty else { return .servers(able) }
        return .unavailable(Self.cannotUpdate(running.map(\.name).joined(separator: ", ")))
    }

    private static func wantsQuestion(_ session: any LanguageServerSession, about plan: RenamePlan) async -> Bool {
        await session.capabilities().willRenameFilters.contains {
            $0.matches(path: plan.oldPath, isFolder: plan.isFolder)
        }
    }

    // MARK: - Asking

    /// Asks the servers together and waits for them within ``referencesBudget``.
    ///
    /// Cancelling the calling task, as Esc does, stops the wait and sends the questions' cancels. Revoke ends the
    /// wait too, through ``renameWait``. A start goes on either way.
    ///
    /// - Returns: The servers as they stood when the wait ended.
    func ask(_ servers: [ReferenceServer], about plan: RenamePlan, form: FileNameForm) async -> [AskedServer] {
        let pause = services.waitDuringRename
        let indicator = Task { [weak form] in
            await pause(Self.updatingReferencesDelay)
            guard !Task.isCancelled else { return }
            form?.showsUpdatingReferences = true
        }
        let questions = servers.map(ServerQuestion.init)
        let (ends, end) = AsyncStream.makeStream(of: Void.self)
        renameWait = end
        let workers = questions.map { question in
            Task { [weak self] in
                guard let self else { return }
                question.answer = await self.answer(of: question, about: plan)
                end.yield()
            }
        }
        let budget = Task {
            await pause(Self.referencesBudget)
            end.finish()
        }
        var left = questions.count
        for await _ in ends {
            left -= 1
            if left == 0 { break }
        }
        indicator.cancel()
        budget.cancel()
        workers.forEach { $0.cancel() }
        renameWait = nil
        return questions.map { AskedServer(name: $0.server.name, session: $0.session, answer: $0.answer) }
    }

    private func answer(of question: ServerQuestion, about plan: RenamePlan) async -> ReferenceAnswer {
        let session: any LanguageServerSession
        switch question.server.source {
        case .running(let running):
            session = running
        case .heldBack:
            return .notStarted
        case .cold(let firstLine):
            // Re-check after await: Revoke may have come since the servers were picked.
            guard serversAllowed else { return .notStarted }
            let servers = servers
            let path = plan.oldPath
            let copy = plan.serverCopy
            // A task of its own, not cancelled with the wait: the pool stops a start cancelled halfway, and the
            // next rename finds the server running.
            let start = Task { try await servers.session(forFile: path, in: copy, firstLine: firstLine) }
            do {
                session = try await start.value
            } catch {
                return .notStarted
            }
            // Re-check after await: the pool may have started this one after Revoke's stop, so it stops again.
            guard serversAllowed else {
                await servers.stopAll()
                return .notStarted
            }
        }
        question.session = session
        guard await Self.wantsQuestion(session, about: plan) else { return .cannot }
        // Asked while it indexes, a server misses what it has not read yet.
        guard await isReady(session) else { return .failed }
        await servers.markUsed(session.key)
        do {
            let sent = try await synchronizeTabs(of: session)
            try Task.checkCancellation()
            let askedAt = Date.now
            let edit = try await session.willRenameFiles([plan.rename])
            let encoding = await session.capabilities().positionEncoding
            return .edit(ReferenceEdit(edit: edit, askedAt: askedAt, sent: sent, encoding: encoding))
        } catch {
            return .failed
        }
    }

    /// Waits until a server is ready; false when it failed or the wait was cancelled.
    private func isReady(_ session: any LanguageServerSession) async -> Bool {
        while !Task.isCancelled {
            switch await session.state() {
            case .ready: return true
            case .failed, .notInstalled: return false
            case .starting, .indexing: try? await Task.sleep(for: Self.readinessCheck)
            }
        }
        return false
    }

    /// Sends a session the open text of its tabs, the first tab of a file for that file.
    ///
    /// - Returns: The text sent, by tab.
    private func synchronizeTabs(of session: any LanguageServerSession) async throws -> [UUID: String] {
        var sent: [UUID: String] = [:]
        var paths = Set<String>()
        for document in tabs {
            // The wait is over: the rename may have closed these paths on the server already.
            try Task.checkCancellation()
            guard let server = document.languageServer.current, server.key == session.key,
                server.session.serial == session.serial,
                document.content == .text
            else { continue }
            let path = Self.serverPath(of: document)
            guard paths.insert(path).inserted else { continue }
            document.languageServer.syncTask?.cancel()
            let text = document.buffer
            sent[document.id] = text
            try await session.synchronize(path: path, text: text)
        }
        return sent
    }

    // MARK: - Moved tabs

    /// Closes the old paths of tabs on their running servers; two tabs of one file close it once.
    func closeOnServers(_ documents: [EditorDocument], moves: inout RenameMoves) async -> [EditorDocument] {
        var closed: [EditorDocument] = []
        var paths = Set<String>()
        for document in documents {
            guard let server = await runningServer(of: document) else { continue }
            let path = Self.serverPath(of: document)
            guard paths.insert(path).inserted else { continue }
            try? await server.session.close(path: path)
            moves.sessions.append(server.session)
            closed.append(document)
        }
        return closed
    }

    func openOnServers(_ documents: [EditorDocument]) async {
        for document in documents {
            guard let server = await runningServer(of: document) else { continue }
            try? await server.session.synchronize(path: Self.serverPath(of: document), text: document.buffer)
        }
    }

    /// Puts moved tabs on their servers under the new paths: the same server while the language stays, another
    /// once it changed or the server's root moved away.
    func followRenames(_ moves: RenameMoves) async {
        let movedFolders = moves.items.filter(\.isFolder).map(\.oldPath)
        for document in tabs {
            guard let tab = moves.tabs[document.id], !tab.readsAgain else { continue }
            let path = Self.serverPath(of: document)
            let firstLine = String(document.buffer.prefix { $0 != "\n" })
            let before = await servers.language(forFile: tab.oldPath, firstLine: firstLine)
            let after = await servers.language(forFile: path, firstLine: firstLine)
            // Re-check after await: the tab may be gone.
            guard tabs.contains(where: { $0 === document }) else { continue }
            let root = document.languageServer.current?.key.root
            let rootMoved = root.map { root in movedFolders.contains { PathKey.isWithin(root, $0) } }
            if before == after, rootMoved != true {
                guard let server = await runningServer(of: document) else { continue }
                try? await server.session.synchronize(path: path, text: document.buffer)
                Task { await refreshSemanticTokens(of: document, on: server) }
            } else {
                await reopenLanguageServer(of: document)
            }
        }
    }

    /// Takes a moved tab off its server and puts it on the one of its new path.
    func reopenLanguageServer(of document: EditorDocument) async {
        await closeLanguageServer(of: document)
        document.languageServer.diagnostics = []
        document.languageServer.semanticTokens = []
        forgetUnusedMembers(of: document)
        document.languageServer.status = .none
        // Not awaited: a server that takes long to start must not hold back the outcome.
        Task { await openLanguageServer(for: document) }
    }

    /// Tells each running server, once, about what moved that it wants to hear of.
    func tellServers(_ sessions: [any LanguageServerSession], about moves: RenameMoves) async {
        var told = Set<LanguageServerKey>()
        for session in sessions {
            guard await session.isAlive(), told.insert(session.key).inserted else { continue }
            let filters = await session.capabilities().didRenameFilters
            let items = moves.items.filter { item in
                filters.contains { $0.matches(path: item.oldPath, isFolder: item.isFolder) }
            }
            guard !items.isEmpty else { continue }
            try? await session.didRenameFiles(items.map(\.rename))
        }
    }

    /// The running servers that know of what is renamed, never a new one.
    func runningSessions(of plan: RenamePlan) async -> [any LanguageServerSession] {
        guard serversAllowed else { return [] }
        if plan.isFolder { return await runningTabServers(in: plan.copy).map(\.session) }
        let firstLine = await firstLine(of: plan)
        return await servers.runningSession(forFile: plan.oldPath, in: plan.serverCopy, firstLine: firstLine).map {
            [$0]
        } ?? []
    }

    /// The running servers of a copy's tabs, one per key.
    func runningTabServers(in copy: URL) async -> [DocumentServer] {
        var found: [DocumentServer] = []
        for document in tabs where document.copy == copy {
            guard let server = document.languageServer.current, !found.contains(where: { $0.key == server.key }),
                await server.session.isAlive()
            else { continue }
            found.append(server)
        }
        return found
    }

    /// The first line of what is renamed, which picks a file's language when its name does not.
    func firstLine(of plan: RenamePlan) async -> String {
        if let document = tabs.first(where: { $0.copy == plan.copy && $0.path == plan.path }) {
            return String(document.buffer.prefix { $0 != "\n" })
        }
        let file = plan.copy.appending(path: plan.path)
        let snapshot = try? await services.files.snapshot(file, readingAtMost: TextFormat.maximumBytes)
        guard case .bytes(let data)? = snapshot else { return "" }
        return String(bytes: data.prefix { $0 != UInt8(ascii: "\n") }, encoding: .utf8) ?? ""
    }
}
