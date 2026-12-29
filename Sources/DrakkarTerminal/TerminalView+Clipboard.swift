import AppKit
import GhosttyKit
import UniformTypeIdentifiers

// Copy, paste and the clipboard requests libghostty makes for programs (OSC 52,
// paste), after Ghostty's App.readClipboard / writeClipboard.
extension TerminalView: NSMenuItemValidation {
    /// Copies the selection (Edit ▸ Copy, ⌘C).
    @IBAction package func copy(_ sender: Any?) {
        performBinding("copy_to_clipboard")
    }

    /// Pastes the clipboard as the user would type it (Edit ▸ Paste, ⌘V).
    @IBAction package func paste(_ sender: Any?) {
        if isCovered || pasteBeyondText() { return }
        performBinding("paste_from_clipboard")
    }

    /// Pastes what libghostty's paste would not get to the program: files and an image alone go to
    /// ``onTransfer`` when it is set, else an image alone is sent as ⌃V.
    ///
    /// - Returns: Whether the clipboard was pasted.
    func pasteBeyondText() -> Bool {
        if let onTransfer, let transfer = pasteboard.terminalTransfer {
            onTransfer(transfer)
            return true
        }
        return pasteImageAsControlV()
    }

    /// Sends ⌃V instead of a paste when the clipboard holds only an image: libghostty
    /// would paste nothing, and Claude Code reads the image from the pasteboard on ⌃V.
    ///
    /// - Returns: Whether ⌃V was sent.
    private func pasteImageAsControlV() -> Bool {
        guard let surface, pasteboard.holdsOnlyImage else { return false }
        onEvent?(.textEntered)
        // kVK_ANSI_V with no text: libghostty encodes it as the real key would be (0x16, or
        // CSI u under the kitty protocol). Text sent with ghostty_surface_text is a paste and
        // would arrive bracketed.
        let vKeyCode: UInt32 = 0x09
        var key = ghostty_input_key_s()
        key.keycode = vKeyCode
        key.mods = GHOSTTY_MODS_CTRL
        key.consumed_mods = GHOSTTY_MODS_NONE
        key.unshifted_codepoint = UnicodeScalar("v").value
        key.action = GHOSTTY_ACTION_PRESS
        _ = ghostty_surface_key(surface, key)
        key.action = GHOSTTY_ACTION_RELEASE
        _ = ghostty_surface_key(surface, key)
        return true
    }

    @IBAction override package func selectAll(_ sender: Any?) {
        performBinding("select_all")
    }

    package func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)):
            guard let surface else { return false }
            return ghostty_surface_has_selection(surface)
        case #selector(paste(_:)):
            return !isCovered
        default:
            return true
        }
    }

    /// Answers a read started in the callback with the requested representations.
    func completeClipboardRead(mimes: [String], listAvailable: Bool, request: UInt) {
        guard let surface, let state = UnsafeMutableRawPointer(bitPattern: request) else { return }
        var contents: [ClipboardContent] = []
        for mime in Set(mimes).sorted() {
            if let data = pasteboard.terminalData(mime: mime) {
                contents.append(ClipboardContent(mime: mime, data: data))
            }
        }
        // Programs may not read the clipboard (TerminalConfiguration): a read is a paste.
        if !contents.isEmpty { onEvent?(.textEntered) }
        let available = listAvailable ? pasteboard.terminalMimeTypes : []
        complete(surface: surface, contents: contents, available: available, state: state)
    }

    /// Refuses a request that needs the user's confirmation: no confirmation dialog is
    /// designed yet, and the configuration avoids such requests.
    func denyClipboardRequest(_ request: UInt) {
        guard let surface, let state = UnsafeMutableRawPointer(bitPattern: request) else { return }
        Self.log.info("Clipboard request needing confirmation was denied")
        ghostty_surface_deny_clipboard_request(surface, state)
    }

    /// Puts what a program copied on the general pasteboard.
    func writeClipboard(_ contents: [ClipboardContent], needsConfirmation: Bool) {
        guard !needsConfirmation else {
            Self.log.info("Clipboard write needing confirmation was dropped")
            return
        }
        let typed = contents.map { (type: NSPasteboard.PasteboardType(mime: $0.mime), data: $0.data) }
        guard !typed.isEmpty else { return }
        pasteboard.declareTypes(typed.map(\.type), owner: nil)
        for item in typed { pasteboard.setData(item.data, forType: item.type) }
    }

    /// Hands copies of the contents to libghostty, which only borrows them for the call.
    private func complete(
        surface: ghostty_surface_t,
        contents: [ClipboardContent],
        available: [String],
        state: UnsafeMutableRawPointer
    ) {
        var strings: [UnsafeMutablePointer<CChar>] = []
        var buffers: [UnsafeMutableRawPointer] = []
        defer {
            strings.forEach { free($0) }
            buffers.forEach { $0.deallocate() }
        }

        var cContents: [ghostty_clipboard_content_s] = []
        for content in contents {
            guard let mime = strdup(content.mime) else { continue }
            strings.append(mime)
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: max(content.data.count, 1), alignment: 1)
            buffers.append(buffer)
            content.data.withUnsafeBytes { bytes in
                if let base = bytes.baseAddress { buffer.copyMemory(from: base, byteCount: bytes.count) }
            }
            cContents.append(
                ghostty_clipboard_content_s(
                    mime: mime,
                    data: buffer.assumingMemoryBound(to: CChar.self),
                    len: content.data.count
                )
            )
        }
        var cAvailable: [UnsafePointer<CChar>] = []
        for mime in available {
            guard let string = strdup(mime) else { continue }
            strings.append(string)
            cAvailable.append(UnsafePointer(string))
        }

        cContents.withUnsafeBufferPointer { contentsBuffer in
            cAvailable.withUnsafeBufferPointer { availableBuffer in
                var completion = ghostty_clipboard_complete_s(
                    contents: contentsBuffer.baseAddress,
                    contents_len: contentsBuffer.count,
                    available: availableBuffer.baseAddress,
                    available_len: availableBuffer.count,
                    confirmed: false,
                    remember: false
                )
                ghostty_surface_complete_clipboard_request(surface, &completion, state)
            }
        }
    }
}

extension NSPasteboard.PasteboardType {
    fileprivate init(mime: String) {
        if mime == "text/plain" {
            self = .string
        } else if let type = UTType(mimeType: mime) {
            self.init(type.identifier)
        } else {
            self.init(mime)
        }
    }
}

extension NSPasteboard {
    /// Whether the pasteboard holds an image and nothing a paste would type: no text, no files.
    var holdsOnlyImage: Bool {
        let declared = types ?? []
        guard !declared.contains(.string), !declared.contains(.fileURL) else { return false }
        return canReadObject(forClasses: [NSImage.self], options: nil)
    }

    /// The data for a MIME type a program asked for, if the pasteboard has it.
    fileprivate func terminalData(mime: String) -> Data? {
        switch mime {
        case "text/plain":
            return terminalText.map { Data($0.utf8) }
        case "text/uri-list":
            let urls = fileURLs
            return urls.isEmpty ? nil : Data(urls.map { $0.absoluteString + "\r\n" }.joined().utf8)
        default:
            return data(forType: NSPasteboard.PasteboardType(mime: mime))
        }
    }

    /// MIME types on the pasteboard, from the declared types only (data is never read).
    fileprivate var terminalMimeTypes: [String] {
        let declared = types ?? []
        let mimeOf: (NSPasteboard.PasteboardType) -> String? = { type in
            guard let mime = UTType(type.rawValue)?.preferredMIMEType else { return nil }
            return mime == "text/plain;charset=utf-8" ? "text/plain" : mime
        }
        var result: [String] = []
        let hasFiles = declared.contains(.fileURL)
        if hasFiles || declared.contains(where: { mimeOf($0) == "text/plain" }) { result.append("text/plain") }
        if hasFiles { result.append("text/uri-list") }
        for type in declared {
            if let mime = mimeOf(type), !result.contains(mime) { result.append(mime) }
        }
        return result
    }

    /// The files on the pasteboard, in their order.
    var fileURLs: [URL] {
        (pasteboardItems ?? []).compactMap { item in
            guard let plist = item.propertyList(forType: .fileURL),
                let url = NSURL(pasteboardPropertyList: plist, ofType: .fileURL) as URL?,
                url.isFileURL
            else { return nil }
            return url
        }
    }
}
