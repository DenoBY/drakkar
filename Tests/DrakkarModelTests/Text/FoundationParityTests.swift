import DrakkarModel
import Foundation
import Testing

/// The model's own text helpers give what the Foundation calls they replace gave.
@Suite("Foundation parity")
struct FoundationParityTests {
    @Test("The whitespace and newline sets hold the scalars CharacterSet holds")
    func whitespaceSets() {
        let pairs: [(ScalarSet, CharacterSet)] = [
            (.whitespaces, .whitespaces), (.newlines, .newlines), (.whitespacesAndNewlines, .whitespacesAndNewlines),
        ]
        for (index, (mine, foundation)) in pairs.enumerated() {
            let differing = (UInt32(0)...0x10FFFF).compactMap(Unicode.Scalar.init).filter {
                mine.contains($0) != foundation.contains($0)
            }
            #expect(differing.isEmpty, "set \(index): \(differing.prefix(5).map(\.value))")
        }
    }

    @Test("Control characters are the Cc and Cf scalars, a path's line breaks and invisible marks among them")
    func controlCharacters() {
        let held: [Unicode.Scalar] = [
            "\n", "\r", "\u{0}", "\u{7F}", "\u{85}", "\u{AD}", "\u{200E}", "\u{FEFF}", "\u{E0001}",
        ]
        for scalar in held {
            #expect(ScalarSet.controlCharacters.contains(scalar), "\(scalar.value)")
        }
        for scalar: Unicode.Scalar in [" ", "a", "*", "\u{2028}", "\u{A0}", "й"] {
            #expect(!ScalarSet.controlCharacters.contains(scalar), "\(scalar.value)")
        }
    }

    #if os(macOS)
        @Test("The control characters are those of CharacterSet, and a path holds one where Foundation finds one")
        func controlCharactersAsFoundation() {
            let differing = (UInt32(0)...0x10FFFF).compactMap(Unicode.Scalar.init).filter {
                ScalarSet.controlCharacters.contains($0) != CharacterSet.controlCharacters.contains($0)
            }
            #expect(differing.isEmpty, "\(differing.prefix(5).map(\.value))")
            let unusable = ScalarSet(charactersIn: "*?[]{}\"\\").union(.controlCharacters)
            let foundation = CharacterSet(charactersIn: "*?[]{}\"\\").union(.controlCharacters)
            for path in ["/a/b", "/a/b[1]", "/a/\nb", "/a/\u{E0001}b", "/a/\u{1D173}", "/a/й", "/a/\"b", "/a/{b}"] {
                #expect(
                    path.unicodeScalars.contains(where: unusable.contains)
                        == (path.rangeOfCharacter(from: foundation) != nil),
                    "\(path.debugDescription)"
                )
            }
        }
    #endif

    @Test("Letters, marks and digits of the common scripts are alphanumerics, as in CharacterSet")
    func alphanumerics() {
        let ranges: [ClosedRange<UInt32>] = [0...0x24F, 0x370...0x52F, 0x3040...0x30FF, 0x4E00...0x4FFF]
        for scalar in ranges.joined().compactMap(Unicode.Scalar.init) {
            #expect(ScalarSet.alphanumerics.contains(scalar) == CharacterSet.alphanumerics.contains(scalar))
        }
    }

    @Test("Trimming takes off what trimmingCharacters takes off")
    func trimming() {
        let texts = [
            "", "   ", "  a b  ", "\t\n x \r\n", "\u{200B}x\u{3000}", " \u{301}a ", "\u{FEFF} KEY=1 ", "--a-b--",
            "\u{85}x\u{2029}",
        ]
        let pairs: [(ScalarSet, CharacterSet)] = [
            (.whitespaces, .whitespaces), (.newlines, .newlines), (.whitespacesAndNewlines, .whitespacesAndNewlines),
            (ScalarSet(charactersIn: "-"), CharacterSet(charactersIn: "-")),
            (
                ScalarSet.whitespaces.union(ScalarSet(charactersIn: "\u{FEFF}")),
                CharacterSet.whitespaces.union(["\u{FEFF}"])
            ),
        ]
        for text in texts {
            for (mine, foundation) in pairs {
                #expect(text.trimming(mine) == text.trimmingCharacters(in: foundation), "\(text.debugDescription)")
                #expect(text.dropFirst(0).trimming(mine) == text.trimmingCharacters(in: foundation))
            }
        }
    }

    #if os(macOS)
        @Test("Texts equal but for case are the ones caseInsensitiveCompare finds the same")
        func caseInsensitive() {
            let pairs = [
                ("Straße", "STRASSE"), ("ﬁle", "FILE"), ("Ǆemal", "ǅemal"), ("e\u{301}", "É"), ("shop", "Shop"),
                ("ı", "I"), ("İ", "i\u{307}"), ("σ", "ς"), ("api", "app"), ("", ""),
            ]
            for (left, right) in pairs {
                #expect(left.equalsIgnoringCase(right) == (left.caseInsensitiveCompare(right) == .orderedSame))
            }
            // Every scalar that has a case against every scalar Foundation or the model folds it together with.
            let cased = (UInt32(0)...0x10FFFF).compactMap(Unicode.Scalar.init).filter {
                $0.properties.changesWhenCaseMapped || $0.properties.changesWhenCaseFolded || $0.properties.isCased
            }
            var groups: [String: [String]] = [:]
            for scalar in cased.map(String.init) {
                groups["fold " + scalar.folding(options: .caseInsensitive, locale: nil), default: []].append(scalar)
                groups["lower " + scalar.lowercased().uppercased().lowercased(), default: []].append(scalar)
            }
            var differing: [String] = []
            for group in groups.values {
                for left in group {
                    for right in group
                    where left.equalsIgnoringCase(right) != (left.caseInsensitiveCompare(right) == .orderedSame) {
                        differing.append("\(left) \(right)")
                    }
                }
            }
            #expect(differing.isEmpty, "\(differing.prefix(5))")
        }
    #endif

    @Test("Two places round the shortest decimal half to even")
    func twoPlaces() {
        let expected: [(Double, String)] = [
            (0, "0.00"), (-0.0, "-0.00"), (0.005, "0.00"), (0.015, "0.02"), (0.125, "0.12"), (1.015, "1.02"),
            (9.995, "10.00"), (123_456.785, "123456.78"), (.leastNonzeroMagnitude, "0.00"), (-0.001, "-0.00"),
            (1e20, "100000000000000000000.00"), (1e23, "100000000000000000000000.00"), (-3.14159, "-3.14"),
            (.infinity, "INF"), (-.infinity, "-INF"), (.nan, "NaN"), (-.nan, "-NaN"),
        ]
        for (value, text) in expected {
            #expect(value.twoPlaces == text, "\(value)")
        }
    }

    #if os(macOS)
        @Test("Two places are what String(format: \"%.2f\") writes in the POSIX locale, as the status line's cost was")
        func twoPlacesAsFormat() {
            var samples: [Double] = [0.025, 0.995, 99.995, 1e-5, 1e15 + 0.5, 1e22, 1e23, .greatestFiniteMagnitude]
            samples += [-0.005, -1.015, .leastNonzeroMagnitude, .infinity, -.infinity, .nan, -.nan]
            // Every x.xx5 below 100: the shortest decimal ends in the 5, which rounds half to even.
            samples += (0..<10_000).map { Double($0 * 10 + 5) / 1000 }
            var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
            for _ in 0..<20_000 {
                seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                let value = Double(seed >> 11) / Double(1 << 53) * [1e-3, 1, 100, 1e4, 1e9, 1e17][Int(seed % 6)]
                samples += [value, (value * 1000).rounded() / 1000]
            }
            let posix = Locale(identifier: "en_US_POSIX")
            for value in samples {
                #expect(value.twoPlaces == String(format: "%.2f", locale: posix, value), "\(value)")
            }
        }

        @Test(
            "One place is what String(format: \"%.1f\") writes, as the token counts were: x.x5 rounds by its binary value"
        )
        func onePlaceAsFormat() {
            var samples: [Double] = [0.05, 0.25, 3.45, 1e15 + 0.5, 1e23, -0.05, .infinity, -.infinity, .nan, -.nan]
            samples += (0..<10_000).map { Double($0 * 10 + 5) / 100 }
            for value in samples {
                #expect(value.onePlace == String(format: "%.1f", value), "\(value)")
            }
        }
    #endif

    @Test("Reset times read as DateFormatter wrote them")
    func resetTimes() throws {
        let now = Date(timeIntervalSince1970: 1_798_000_000)
        let zones = try ["UTC", "Europe/Moscow", "America/New_York", "Asia/Kathmandu", "Pacific/Chatham"].map {
            try #require(TimeZone(identifier: $0))
        }
        for zone in zones {
            for step in 0..<400 {
                let date = now.addingTimeInterval(Double(step) * 3 * 3607)
                let ahead = date.timeIntervalSince(now)
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = zone
                formatter.dateFormat = ahead < 24 * 3600 ? "HH:mm" : ahead <= 7 * 24 * 3600 ? "EEE HH:mm" : "MMM d"
                #expect(UsageText.resetTime(date, now: now, timeZone: zone) == formatter.string(from: date))
            }
        }
    }

    @Test("Two digits are what %02d prints")
    func twoDigits() {
        for number in [0, 5, 8, 12, 59, 123, -5, -12] {
            #expect(number.twoDigits == String(format: "%02d", number))
        }
    }

    @Test("A process start Claude Code writes reads as DateFormatter read it")
    func processStart() {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        let samples = [
            "Fri Oct 16 23:25:00 2026", "Mon Nov  9 04:05:06 2026", "Sat Feb 29 00:00:00 2028",
            "Thu Jan  1 00:00:00 1970",
            "Sun Dec 31 23:59:59 2000", "Tue Mar  1 12:00:00 1900", "Fri Feb 30 10:00:00 2026",
            "Fri Oct 16 24:00:00 2026",
            "Fri Oct 16 23:25 2026", "Fri Octo 16 23:25:00 2026", "", "Fri Oct 16 23:25:00",
        ]
        for sample in samples {
            let expected = formatter.date(from: sample.split(whereSeparator: \.isWhitespace).joined(separator: " "))
            #expect(LiveSession.processStart(sample) == expected, "\(sample)")
        }
    }

    @Test("An image's name is its file's name without the extension, as NSString on macOS gives it")
    func imageName() {
        // macOS's answers: Foundation on Linux takes the dot off `12.` too.
        let names = [
            "/tmp/12.png": "12", "12.png": "12", "/a/b.c/12": "12", "/a/.hidden": ".hidden", "/a/12.tar.gz": "12.tar",
            "/a/12.": "12.",
        ]
        for (path, name) in names {
            #expect(TranscriptParser.imageName(path) == name, "\(path)")
            #if canImport(Darwin)
                #expect(((path as NSString).lastPathComponent as NSString).deletingPathExtension == name, "\(path)")
            #endif
        }
    }

    @Test("One place after the point is what String(format: \"%.1f\") writes, for the token counts of a transcript")
    func onePlace() {
        let counts =
            Array(stride(from: 1000, through: 300_000, by: 7)) + Array(stride(from: 1_000_000, to: 9_000_000, by: 4999))
        for count in counts {
            for value in [Double(count) / 1000, Double(count) / 1_000_000] {
                #expect(value.onePlace == String(format: "%.1f", value), "\(value)")
            }
        }
    }

    @Test("A text's lines split at each line feed as components(separatedBy:) split them, a CR before it kept")
    func lines() {
        // As macOS's Foundation splits them, by UTF-16 unit: the Linux one splits by character, and there `\r\n` is
        // one character, which it does not split.
        let split: KeyValuePairs<String, [String]> = [
            "": [""], "a": ["a"], "a\nb": ["a", "b"], "\n": ["", ""], "a\n\nb\n": ["a", "", "b", ""],
            "a\r\nb": ["a\r", "b"], "é\u{301}\nx": ["é\u{301}", "x"], "\r\n\r\n": ["\r", "\r", ""],
        ]
        for (text, expected) in split {
            let lines = text.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
                .map { String(Substring($0)) }
            #expect(lines == expected, "\(text.debugDescription)")
            #if os(macOS)
                #expect(lines == text.components(separatedBy: "\n"), "\(text.debugDescription)")
            #endif
        }
    }

    @Test("Paths join and part as NSString's path methods do on macOS")
    func paths() {
        let joined = [
            "/usr/bin": "/usr/bin/claude", "/usr/bin/": "/usr/bin/claude", "/": "/claude", "//": "/claude",
            "a//b//": "a/b/claude", "bin": "bin/claude", ".": "./claude", "~": "~/claude", "a/": "a/claude",
            "": "claude",
        ]
        for (folder, path) in joined {
            #expect(PathText.appending("claude", to: folder) == path, "\(folder)")
            #if canImport(Darwin)
                #expect((folder as NSString).appendingPathComponent("claude") == path, "\(folder)")
            #endif
        }
        // A path, its parent and its last part.
        let parts = [
            ["/a/b", "/a", "b"], ["/a", "/", "a"], ["/", "/", "/"], ["/a/b/", "/a", "b"], ["a", "", "a"],
            ["/a//b", "/a", "b"], ["//a", "/", "a"], ["/a/b//", "/a", "b"], ["", "", ""],
            ["/a/b c/d.e", "/a/b c", "d.e"],
        ]
        for part in parts {
            let (path, parent, last) = (part[0], part[1], part[2])
            #expect(PathText.parent(of: path) == parent, "\(path)")
            #expect(PathText.lastPart(of: path) == last, "\(path)")
            #if canImport(Darwin)
                #expect((path as NSString).deletingLastPathComponent == parent, "\(path)")
                #expect((path as NSString).lastPathComponent == last, "\(path)")
            #endif
        }
    }

    @Test("Versions order number by number as compare(_:options: .numeric) orders them on macOS")
    func numericOrder() {
        let earlier = [
            ("2.1.313", "2.1.314"), ("2.1", "2.1.314"), ("2.1.0", "2.1.314"), ("2.001.313", "2.1.314"),
            ("2.1.0314", "2.1.314.0"), ("2.0.999", "2.1.314"), ("", "2.1.314"),
        ]
        let notEarlier = [
            ("2.1.314", "2.1.314"), ("2.1.315", "2.1.314"), ("2.1.314.1", "2.1.314"), ("2.01.314", "2.1.314"),
            ("2.1.0314", "2.1.314"), ("02.1.314", "2.1.314"), ("10.0.0", "2.1.314"), ("2.1.3140", "2.1.314"),
            ("2.2", "2.1.314"), ("2.1.314.0", "2.1.314"), ("2.1.99999999999999999999999", "2.1.314"),
            ("3", "2.1.314"), ("2.1.314", "2.1.0314"), ("2.1.1000", "2.1.314"), ("2.1.314", ""),
        ]
        for ((left, right), precedes) in earlier.map({ ($0, true) }) + notEarlier.map({ ($0, false) }) {
            #expect(left.numericallyPrecedes(right) == precedes, "\(left) \(right)")
            #if canImport(Darwin)
                #expect((left.compare(right, options: .numeric) == .orderedAscending) == precedes, "\(left) \(right)")
            #endif
        }
    }

    @Test("A matcher of tool names matches what an ICU regular expression matched")
    func toolMatchers() {
        let names = ["mcp__drakkar__.*", "mcp__.*__flow_.*", "^Edit$", "Ed.t", "[", "Notebook(Edit)?", "\\w+Write"]
        let tools = [
            "Edit", "MultiEdit", "NotebookEdit", "Bash", "mcp__drakkar__flow_get", "mcp__x__flow_save", "Write",
        ]
        for name in names {
            for tool in tools {
                let icu = tool.range(of: name, options: .regularExpression) != nil
                #expect(ClaudeToolFilters.matches(tool: tool, tools: name) == icu, "\(name) on \(tool)")
            }
        }
    }
}
