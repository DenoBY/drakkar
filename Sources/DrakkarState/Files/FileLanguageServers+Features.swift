import DrakkarCore
import DrakkarModel
import Foundation

/// What a language server offers an editor, for the completion and signature popups.
package struct LanguageFeatures: Sendable, Hashable {
    package var encoding: PositionEncoding
    package var completionTriggers: [String]
    package var signatureTriggers: [String]
    package var signatureRetriggers: [String]
    package var resolvesCompletion: Bool
    package var hasCompletion: Bool
    package var hasSignatureHelp: Bool
    package var hasDefinition: Bool
    /// Short name of the server: `pyright`.
    package var name: String
}

/// What the servers answer about a tab's text: completions, signatures and definitions.
extension FileLanguageServers {
    /// What the file's server can do; `nil` while none serves it.
    package func languageFeatures(of document: EditorDocument) -> LanguageFeatures? {
        guard let server = document.languageServer.current else { return nil }
        let capabilities = server.capabilities
        return LanguageFeatures(
            encoding: capabilities.positionEncoding,
            completionTriggers: capabilities.completionTriggerCharacters,
            signatureTriggers: capabilities.signatureTriggerCharacters,
            signatureRetriggers: capabilities.signatureRetriggerCharacters,
            resolvesCompletion: capabilities.completionResolve,
            hasCompletion: capabilities.hasCompletion,
            hasSignatureHelp: capabilities.hasSignatureHelp,
            hasDefinition: capabilities.hasDefinition,
            name: server.name
        )
    }

    /// Asks the server for completions at a position of the text the editor shows now.
    package func completions(
        for document: EditorDocument,
        at position: BufferPosition,
        trigger: CompletionTriggerKind,
        character: String?
    ) async -> CompletionList? {
        guard let server = await liveServer(of: document), server.capabilities.hasCompletion else { return nil }
        let path = Self.serverPath(of: document)
        do {
            document.languageServer.syncTask?.cancel()
            try await server.session.synchronize(path: path, text: document.buffer)
            return try await server.session.completion(path: path, at: position, trigger: trigger, character: character)
        } catch {
            Self.log.debug("Completion failed", error: error)
            return nil
        }
    }

    /// Fills an item with its detail, documentation and auto-import edits.
    package func resolve(_ item: CompletionItem, for document: EditorDocument) async -> CompletionItem {
        guard let server = document.languageServer.current, server.capabilities.completionResolve else { return item }
        return (try? await server.session.resolve(item)) ?? item
    }

    /// Asks for the signature of the call around a position.
    package func signature(
        for document: EditorDocument,
        at position: BufferPosition,
        trigger: CompletionTriggerKind,
        character: String?,
        isRetrigger: Bool
    ) async -> SignatureHint? {
        guard let server = await liveServer(of: document), server.capabilities.hasSignatureHelp else { return nil }
        let path = Self.serverPath(of: document)
        do {
            document.languageServer.syncTask?.cancel()
            try await server.session.synchronize(path: path, text: document.buffer)
            return try await server.session.signatureHelp(
                path: path,
                at: position,
                trigger: trigger,
                character: character,
                isRetrigger: isRetrigger
            )
        } catch {
            return nil
        }
    }

    /// Whether the server has a definition for the symbol at a position, for the ⌘-hover link.
    ///
    /// Only a ready server is asked; failures read as no target and post no notice.
    package func hasDefinition(in document: EditorDocument, at position: BufferPosition) async -> Bool {
        guard case .ready = document.languageServer.status, let server = await liveServer(of: document),
            server.capabilities.hasDefinition, case .ready = document.languageServer.status
        else { return false }
        let path = Self.serverPath(of: document)
        do {
            document.languageServer.syncTask?.cancel()
            try await server.session.synchronize(path: path, text: document.buffer)
            return try await !server.session.definition(path: path, at: position).isEmpty
        } catch {
            return false
        }
    }

    /// Opens the definition of the symbol at a position (⌘-click, the context menu).
    ///
    /// `quietly` posts no notice when the server finds nothing, as for a ⌘-click on a word the
    /// hover link has not asked about yet.
    package func goToDefinition(
        in document: EditorDocument,
        at position: BufferPosition,
        quietly: Bool = false
    ) async {
        guard let target = await definition(in: document, at: position, quietly: quietly) else { return }
        openDefinition(target)
    }

    /// Where the server says the symbol at a position of a tab is defined; `nil` when nowhere in the
    /// project, after a notice that says why unless `quietly`.
    func definition(in document: EditorDocument, at position: BufferPosition, quietly: Bool) async
        -> DefinitionTarget?
    {
        guard let server = await liveServer(of: document, restartingFailed: !quietly), server.capabilities.hasDefinition
        else {
            if !quietly {
                let error = ProjectFilesError.failed("No language server serves \(document.name)")
                delegate?.fail("No definition found", error)
            }
            return nil
        }
        let path = Self.serverPath(of: document)
        let locations: [LSPLocation]
        do {
            document.languageServer.syncTask?.cancel()
            try await server.session.synchronize(path: path, text: document.buffer)
            locations = try await server.session.definition(path: path, at: position)
        } catch {
            if !quietly { delegate?.fail("Go to definition failed", error) }
            return nil
        }
        // Re-check after await: the tab may be gone.
        guard tabs.contains(where: { $0 === document }) else { return nil }
        return target(of: locations, encoding: server.capabilities.positionEncoding, quietly: quietly)
    }

    /// The first of a server's locations, inside the project; `nil` after a notice that says why,
    /// unless `quietly` and the server found nothing.
    func target(of locations: [LSPLocation], encoding: PositionEncoding, quietly: Bool) -> DefinitionTarget? {
        guard let location = locations.first, let url = URL(string: location.uri.rawValue), url.isFileURL else {
            if locations.isEmpty, !quietly {
                project?.notice = .done(
                    title: "No definition found",
                    detail: "The server knows nothing under the caret"
                )
            }
            return nil
        }
        guard let place = delegate?.locate(url) else {
            project?.notice = .done(title: "Defined outside the project", detail: url.path(percentEncoded: false))
            return nil
        }
        return DefinitionTarget(copy: place.copy, path: place.path, start: location.range.start, encoding: encoding)
    }

    /// Opens a definition in a tab, with the caret on it.
    package func openDefinition(_ target: DefinitionTarget) {
        guard let delegate else { return }
        // The target's text is needed to convert the server's position; it is opened first.
        let opened = delegate.open(target.path, in: target.copy, at: nil, mode: .tab)
        Task { [weak self] in
            await self?.reveal(target.start, in: opened, encoding: target.encoding)
        }
    }

    private func reveal(_ position: LSPPosition, in document: EditorDocument, encoding: PositionEncoding) async {
        for _ in 0..<50 where document.content == .loading {
            try? await Task.sleep(for: .milliseconds(20))
        }
        let lines = FilesStore.lines(document.buffer)
        guard let place = encoding.bufferPosition(of: position, in: lines) else { return }
        document.show(.line(place.line + 1, column: place.column, length: 0))
    }
}
