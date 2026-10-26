import Foundation
import GhosttyKit

/// A surface action with every value copied out of libghostty's borrowed memory.
enum SurfaceAction: Sendable {
    case event(TerminalEvent)
    case mouseShape(UInt32)
    case mouseVisible(Bool)
    case hoverLink(String?)
    case cellSize(width: UInt32, height: UInt32)
    case rendererHealthy(Bool)
    /// A password prompt came up (`true`) or went away (`false`).
    case passwordPrompt(Bool)
    /// How many matches find has; `nil` when its search ended.
    case searchTotal(Int?)
    /// The current match of find, newest first; `nil` when none is.
    case searchSelected(Int?)
    /// The screen moved in the scrollback or the scrollback grew.
    case scrollbar(TerminalScrollbar)
}

/// One clipboard representation copied out of libghostty.
struct ClipboardContent: Sendable {
    let mime: String
    let data: Data
}

/// The C callbacks libghostty calls, possibly from its own threads.
///
/// Each one copies what it needs from the C arguments, then hops to the main actor
/// (TERM-1, TERM-2). Callbacks reach their target through the app's ``AppToken`` or
/// the surface's ``SurfaceToken``, whose weak references may be `nil` by the time the
/// hop runs; other pointers travel as bit patterns.
enum GhosttyCallbacks {
    nonisolated static func wakeup(_ userdata: UnsafeMutableRawPointer?) {
        guard let token = AppToken.from(userdata) else { return }
        Task { @MainActor in token.app?.tick() }
    }

    nonisolated static func action(_: ghostty_app_t?, target: ghostty_target_s, action: ghostty_action_s) -> Bool {
        guard target.tag == GHOSTTY_TARGET_SURFACE,
            let surface = target.target.surface,
            // The action callback carries no userdata, so the token comes from the surface.
            // This getter may run off main (at this pin action_cb runs inside
            // ghostty_app_tick on main); it only reads a field set at creation
            // (`return surface.userdata` in apprt/embedded.zig).
            let token = SurfaceToken.from(ghostty_surface_userdata(surface)),
            let (copied, performed) = copy(action, handlesChildExit: token.handlesChildExit)
        else { return false }
        Task { @MainActor in token.view?.handle(copied) }
        return performed
    }

    nonisolated static func readClipboard(
        _ userdata: UnsafeMutableRawPointer?,
        _ location: ghostty_clipboard_e,
        _ state: UnsafeMutableRawPointer?,
        mimes: [String],
        listAvailable: Bool
    ) -> ghostty_clipboard_read_result_e {
        guard location == GHOSTTY_CLIPBOARD_STANDARD, let token = SurfaceToken.from(userdata), let state else {
            return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED
        }
        let request = UInt(bitPattern: state)
        Task { @MainActor in
            token.view?.completeClipboardRead(mimes: mimes, listAvailable: listAvailable, request: request)
        }
        return GHOSTTY_CLIPBOARD_READ_STARTED
    }

    /// Copies a C array of C strings.
    nonisolated static func strings(_ pointers: UnsafePointer<UnsafePointer<CChar>?>?, count: Int) -> [String] {
        guard let pointers else { return [] }
        return (0..<count).compactMap { pointers[$0].map { String(cString: $0) } }
    }

    nonisolated static func confirmReadClipboard(
        _ userdata: UnsafeMutableRawPointer?,
        _ state: UnsafeMutableRawPointer?
    ) {
        guard let token = SurfaceToken.from(userdata), let state else { return }
        let request = UInt(bitPattern: state)
        Task { @MainActor in token.view?.denyClipboardRequest(request) }
    }

    nonisolated static func writeClipboard(
        _ userdata: UnsafeMutableRawPointer?,
        _ location: ghostty_clipboard_e,
        _ contents: UnsafePointer<ghostty_clipboard_content_s>?,
        _ count: Int,
        _ confirm: Bool
    ) {
        guard location == GHOSTTY_CLIPBOARD_STANDARD, let token = SurfaceToken.from(userdata), let contents else {
            return
        }
        var copied: [ClipboardContent] = []
        for index in 0..<count {
            let content = contents[index]
            guard let mime = content.mime else { continue }
            let data = content.data.map { Data(bytes: $0, count: content.len) } ?? Data()
            copied.append(ClipboardContent(mime: String(cString: mime), data: data))
        }
        Task { @MainActor in token.view?.writeClipboard(copied, needsConfirmation: confirm) }
    }

    nonisolated static func closeSurface(_ userdata: UnsafeMutableRawPointer?, processAlive: Bool) {
        guard let token = SurfaceToken.from(userdata) else { return }
        Task { @MainActor in token.view?.handle(.event(.closeRequested(processAlive: processAlive))) }
    }

    /// Copies the actions Drakkar handles; `performed` is what libghostty is told.
    ///
    /// A child exit counts as performed only when the app shows its own notice; otherwise
    /// libghostty prints its "Process exited" line in the pane (`childExited` in Surface.zig).
    /// Either way, a key pressed afterwards still asks to close the surface.
    private nonisolated static func copy(
        _ action: ghostty_action_s,
        handlesChildExit: Bool
    ) -> (SurfaceAction, performed: Bool)? {
        if let event = event(action) {
            if case .childExited = event { return (.event(event), handlesChildExit) }
            return (.event(event), true)
        }
        return viewAction(action).map { ($0, true) }
    }

    /// Actions the app sees as ``TerminalEvent``s.
    private nonisolated static func event(_ action: ghostty_action_s) -> TerminalEvent? {
        let value = action.action
        switch action.tag {
        case GHOSTTY_ACTION_SET_TITLE:
            return .titleChanged(string(value.set_title.title))
        case GHOSTTY_ACTION_PWD:
            return .workingDirectoryChanged(string(value.pwd.pwd))
        case GHOSTTY_ACTION_RING_BELL:
            return .bell
        case GHOSTTY_ACTION_DESKTOP_NOTIFICATION:
            let notification = value.desktop_notification
            return .desktopNotification(title: string(notification.title), body: string(notification.body))
        case GHOSTTY_ACTION_PROGRESS_REPORT:
            return .progress(progress(value.progress_report))
        case GHOSTTY_ACTION_COMMAND_FINISHED:
            let finished = value.command_finished
            let code = finished.exit_code < 0 ? nil : Int(finished.exit_code)
            return .commandFinished(exitCode: code, duration: .nanoseconds(Int64(finished.duration)))
        case GHOSTTY_ACTION_SHOW_CHILD_EXITED:
            let exited = value.child_exited
            return .childExited(exitCode: exited.exit_code, runtime: .milliseconds(Int64(exited.timetime_ms)))
        case GHOSTTY_ACTION_OPEN_URL:
            // Reported as performed even when the app ignores it: otherwise libghostty
            // falls back to opening the URL itself, bypassing the app.
            return .openURL(string(value.open_url.url, length: Int(value.open_url.len)))
        default:
            return nil
        }
    }

    /// Actions the view handles itself (pointer, metrics, health).
    private nonisolated static func viewAction(_ action: ghostty_action_s) -> SurfaceAction? {
        let value = action.action
        switch action.tag {
        case GHOSTTY_ACTION_MOUSE_SHAPE:
            return .mouseShape(value.mouse_shape.rawValue)
        case GHOSTTY_ACTION_MOUSE_VISIBILITY:
            return .mouseVisible(value.mouse_visibility == GHOSTTY_MOUSE_VISIBLE)
        case GHOSTTY_ACTION_MOUSE_OVER_LINK:
            let link = value.mouse_over_link
            return .hoverLink(link.len > 0 ? string(link.url, length: link.len) : nil)
        case GHOSTTY_ACTION_CELL_SIZE:
            return .cellSize(width: value.cell_size.width, height: value.cell_size.height)
        case GHOSTTY_ACTION_RENDERER_HEALTH:
            return .rendererHealthy(value.renderer_health == GHOSTTY_RENDERER_HEALTH_HEALTHY)
        // A surface sends on and off as its prompt comes and goes (`passwordInput` in Surface.zig);
        // toggle only comes from a keybinding, and Drakkar binds none.
        case GHOSTTY_ACTION_SECURE_INPUT where value.secure_input != GHOSTTY_SECURE_INPUT_TOGGLE:
            return .passwordPrompt(value.secure_input == GHOSTTY_SECURE_INPUT_ON)
        default:
            return screenAction(action)
        }
    }

    /// Find and scrollback positions, which the view passes on to its find card and scroller.
    private nonisolated static func screenAction(_ action: ghostty_action_s) -> SurfaceAction? {
        let value = action.action
        switch action.tag {
        case GHOSTTY_ACTION_SEARCH_TOTAL:
            let total = value.search_total.total
            return .searchTotal(total < 0 ? nil : Int(total))
        case GHOSTTY_ACTION_SEARCH_SELECTED:
            let selected = value.search_selected.selected
            return .searchSelected(selected < 0 ? nil : Int(selected))
        case GHOSTTY_ACTION_SCROLLBAR:
            let bar = value.scrollbar
            return .scrollbar(
                TerminalScrollbar(
                    total: Int(clamping: bar.total),
                    offset: Int(clamping: bar.offset),
                    length: Int(clamping: bar.len)
                )
            )
        default:
            return nil
        }
    }

    private nonisolated static func progress(_ report: ghostty_action_progress_report_s) -> TerminalProgress? {
        let percent = report.progress < 0 ? nil : Int(report.progress)
        switch report.state {
        case GHOSTTY_PROGRESS_STATE_SET: return TerminalProgress(state: .normal, percent: percent)
        case GHOSTTY_PROGRESS_STATE_ERROR: return TerminalProgress(state: .error, percent: percent)
        case GHOSTTY_PROGRESS_STATE_INDETERMINATE: return TerminalProgress(state: .indeterminate, percent: nil)
        case GHOSTTY_PROGRESS_STATE_PAUSE: return TerminalProgress(state: .paused, percent: percent)
        default: return nil
        }
    }

    private nonisolated static func string(_ pointer: UnsafePointer<CChar>?) -> String {
        pointer.map { String(cString: $0) } ?? ""
    }

    private nonisolated static func string(_ pointer: UnsafePointer<CChar>?, length: Int) -> String {
        guard let pointer, length > 0 else { return "" }
        return String(bytes: UnsafeRawBufferPointer(start: pointer, count: length), encoding: .utf8) ?? ""
    }
}
