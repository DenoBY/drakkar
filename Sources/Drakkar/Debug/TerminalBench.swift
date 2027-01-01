#if DEBUG
import AppKit
import DrakkarModel
import DrakkarTerminal
import Foundation

/// `DRAKKAR_HARNESS=terminal-bench` with `DRAKKAR_HARNESS_STATE=flood|keys|interrupt|snapshot`.
///
/// `DRAKKAR_BENCH_READER=none|fast|slow|stuck`, `DRAKKAR_BENCH_COUNT=<MiB, keys, ^Cs or snapshots>`,
/// `DRAKKAR_BENCH_OUT=<file>` for the raw numbers as JSON. Only an optimized build tells anything:
/// `swift build -c release -Xswiftc -DDEBUG`.
final class TerminalBench {
    enum Kind: String {
        case flood, keys, interrupt, snapshot
    }

    enum Reader: String {
        case none, fast, slow, stuck
    }

    private struct Report: Encodable {
        var kind: String
        var reader: String
        var values: [String: [Double]]
    }

    private static let log = DrakkarLog(.terminal)
    private static let slowBytesPerSecond = 2_000_000.0

    private let kind: Kind
    private let reader: Reader
    private let count: Int
    private let output: URL
    private let folder: URL
    private let terminal: TerminalView
    private let window: NSWindow
    private let activity: any NSObjectProtocol
    private var keySentAt = 0.0
    private var reading: Task<[String: [Double]], Never>?

    init?(app: TerminalApp) {
        let environment = ProcessInfo.processInfo.environment
        guard let kind = environment["DRAKKAR_HARNESS_STATE"].flatMap(Kind.init),
            let output = environment["DRAKKAR_BENCH_OUT"]
        else { return nil }
        self.kind = kind
        reader = environment["DRAKKAR_BENCH_READER"].flatMap(Reader.init) ?? .none
        count = environment["DRAKKAR_BENCH_COUNT"].flatMap(Int.init) ?? 100
        self.output = URL(filePath: output)
        folder = FileManager.default.temporaryDirectory.appending(path: "drakkar-bench-\(UUID().uuidString)")
        let script = folder.appending(path: "bench.pl")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Self.program.write(to: script, atomically: true, encoding: .utf8)
        } catch {
            Self.log.error("The bench's program not written", error: error)
            return nil
        }
        let command =
            kind == .keys
            ? "/bin/cat" : "/usr/bin/perl '\(script.path)' \(kind.rawValue) \(count) '\(folder.path)/times'"
        terminal = TerminalView(app: app, launch: TerminalLaunch(command: command, exitNotice: .app))
        // The user keeps typing in their own app: this one never comes to the front and is not put to sleep there.
        NSApp.setActivationPolicy(.prohibited)
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
            reason: "Measuring a terminal"
        )
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 640),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
    }

    func start() -> Self {
        window.ignoresMouseEvents = true
        window.contentView = terminal
        if let screen = NSScreen.main?.visibleFrame {
            window.setFrameOrigin(NSPoint(x: screen.maxX - window.frame.width, y: screen.minY))
        }
        window.orderBack(nil)
        window.makeFirstResponder(terminal)
        terminal.onEvent = { [weak self] event in
            if event == .textEntered { self?.keySentAt = Self.now }
        }
        Task {
            try? await Task.sleep(for: .seconds(1))
            openReader()
            try? await Task.sleep(for: .milliseconds(200))
            var values = await measure()
            values["active"] = [NSApp.isActive ? 1 : 0]
            values["visible"] = [window.occlusionState.contains(.visible) ? 1 : 0]
            reading?.cancel()
            if let reading { values.merge(await reading.value) { $1 } }
            finish(Report(kind: kind.rawValue, reader: reader.rawValue, values: values))
        }
        return self
    }

    private func finish(_ report: Report) {
        do {
            try JSONEncoder().encode(report).write(to: output)
            try FileManager.default.removeItem(at: folder)
        } catch {
            Self.log.error("The bench's numbers not written", error: error)
        }
        exit(0)
    }

    private func measure() async -> [String: [Double]] {
        switch kind {
        case .flood: await flood()
        case .keys: await keys()
        case .interrupt: await interrupts()
        case .snapshot: await snapshots()
        }
    }

    private func openReader() {
        guard reader != .none, let tap = terminal.openTap() else { return }
        reading = Task.detached { [reader] in await Self.read(tap, as: reader) }
    }

    private nonisolated static func read(_ tap: TerminalTap, as reader: Reader) async -> [String: [Double]] {
        var output = 0.0
        var snapshots = 0.0
        while let piece = await tap.next() {
            let bytes: Double
            switch piece {
            case .snapshot(_, let snapshot, _):
                snapshots += 1
                bytes = Double(snapshot.count)
            case .output(let taken):
                output += Double(taken.count)
                bytes = Double(taken.count)
            case .resized, .gap: bytes = 0
            }
            if reader == .slow { try? await Task.sleep(for: .seconds(bytes / slowBytesPerSecond)) }
            if reader == .stuck { try? await Task.sleep(for: .seconds(3600)) }
        }
        return ["readerOutput": [output], "readerSnapshots": [snapshots]]
    }

    private func flood() async -> [String: [Double]] {
        let late = Task {
            var late: [Double] = []
            while !Task.isCancelled {
                let due = Self.now + 8
                try? await Task.sleep(for: .milliseconds(8))
                if !Task.isCancelled { late.append(Self.now - due) }
            }
            return late
        }
        press("\r", code: 0x24)
        let times = await lines(1)
        late.cancel()
        return ["flood": times.first ?? [], "mainLate": await late.value]
    }

    private func keys() async -> [String: [Double]] {
        let keysPerLine = 40
        var values: [String: [Double]] = ["event": [], "key": []]
        for index in 0..<count {
            if index > 0, index % keysPerLine == 0 {
                press("\r", code: 0x24)
                try? await Task.sleep(for: .milliseconds(100))
            }
            try? await Task.sleep(for: .microseconds(Int.random(in: 8000...16_000)))
            let before = cursor
            let start = Self.now
            press("a", code: 0x00)
            while cursor == before, Self.now - start < 1000 {
                leaveTerminalLockFree()
            }
            let echoed = Self.now
            values["event"]?.append(echoed - start)
            values["key"]?.append(echoed - keySentAt)
        }
        return values
    }

    private func interrupts() async -> [String: [Double]] {
        var values: [String: [Double]] = ["signal": [], "drained": []]
        press("\r", code: 0x24)
        for index in 0..<count {
            try? await Task.sleep(for: .microseconds(Int.random(in: 150_000...300_000)))
            let start = Self.now
            press("\u{3}", code: 0x08, modifiers: .control)
            guard let times = await lines(index + 1).last, times.count == 2 else { break }
            values["signal"]?.append(times[0] - start)
            values["drained"]?.append(times[1] - start)
        }
        return values
    }

    private func snapshots() async -> [String: [Double]] {
        press("\r", code: 0x24)
        _ = await lines(1)
        guard let tap = terminal.openTap(), await tap.next() != nil else { return [:] }
        var values: [String: [Double]] = [:]
        for (name, scope) in [("screen", TerminalTap.Scope.screen), ("scrollback", .scrollback)] {
            for _ in 0..<count {
                try? await Task.sleep(for: .milliseconds(60))
                let start = Self.now
                tap.requestSnapshot(scope)
                guard case .snapshot(_, let bytes, _) = await tap.next() else { return values }
                values[name, default: []].append(Self.now - start)
                values["\(name)Bytes"] = [Double(bytes.count)]
            }
        }
        return values
    }

    private func leaveTerminalLockFree() {
        let start = Self.now
        while Self.now - start < 0.002 {}
    }

    private var cursor: CGFloat {
        terminal.firstRect(forCharacterRange: NSRange(location: 0, length: 0), actualRange: nil).minX
    }

    private func lines(_ count: Int) async -> [[Double]] {
        while true {
            let text = (try? String(contentsOf: folder.appending(path: "times"), encoding: .utf8)) ?? ""
            let whole = text.split(separator: "\n", omittingEmptySubsequences: false).dropLast()
            if whole.count >= count { return whole.map { $0.split(separator: " ").compactMap { Double($0) } } }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func press(_ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags = []) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = NSEvent.keyEvent(
                with: type,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: modifiers.contains(.control) ? "c" : characters,
                isARepeat: false,
                keyCode: code
            )
            if let event { window.sendEvent(event) }
        }
    }

    private nonisolated static var now: Double {
        Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1e6
    }

    private static let program = #"""
        use strict;
        use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC);
        my ($kind, $count, $out) = @ARGV;
        my ($signalled, $block) = (0, "");
        $SIG{INT} = sub { $signalled ||= now() };
        system("stty -icanon -echo min 1");
        for (my $line = 0; length($block) < 65400; $line++) {
            $block .= sprintf("%s%08d the quick brown fox jumps over the lazy dog 0123456789 abcdefghijklmnop\e[0m\n",
                $line % 8 ? "" : "\e[38;2;200;120;40m", $line);
        }
        sub now { clock_gettime(CLOCK_MONOTONIC) * 1000 }
        sub note {
            open(my $file, ">>", $out) or die;
            print $file join(" ", @_), "\n";
            close($file);
        }
        sub flood {
            for (1 .. $_[0] * 16) {
                for (my $at = 0; $at < length($block);) {
                    my $wrote = syswrite(STDOUT, $block, length($block) - $at, $at);
                    return if $signalled;
                    exit 1 unless defined $wrote;
                    $at += $wrote;
                }
            }
        }
        sub answer {
            syswrite(STDOUT, "\e[6n");
            while (sysread(STDIN, my $byte, 1)) { last if $byte eq "R" }
        }
        sysread(STDIN, my $go, 1);
        if ($kind eq "interrupt") {
            for (1 .. $count) {
                $signalled = 0;
                flood(1_000_000);
                my $at = $signalled;
                answer();
                note($at, now());
                select(undef, undef, undef, 0.1);
            }
        } else {
            flood(32);
            answer();
            my $start = now();
            flood($count) if $kind eq "flood";
            answer();
            note(now() - $start);
        }
        sleep(3600);
        """#
}
#endif
