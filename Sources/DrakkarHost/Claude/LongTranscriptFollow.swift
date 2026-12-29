import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

struct LongTranscriptFollow: Sendable {
    private struct End {
        var parser: TranscriptParser
        let start: UInt64
        let end: UInt64

        private var bytesBefore: Int { Int(start) }

        mutating func reading() -> TranscriptReading {
            var reading = parser.reading()
            reading.mostBefore = bytesBefore
            return reading
        }
    }

    private struct Progress {
        private var end: End?
        private var parser = TranscriptParser()
        private var unreadByWhole: [FileAppend] = []

        init(end: End) { self.end = end }

        var isWhole: Bool { end == nil }

        mutating func take(_ append: FileAppend) {
            if append == .truncated { (end, unreadByWhole) = (nil, []) }
            guard end != nil else { return parser.take(append) }
            unreadByWhole.append(append)
            end?.parser.take(append)
        }

        mutating func take(whole read: TranscriptParser) {
            let wasCutShortMeanwhile = isWhole
            guard !wasCutShortMeanwhile else { return }
            parser = read
            for append in unreadByWhole { parser.take(append) }
            (end, unreadByWhole) = (nil, [])
        }

        mutating func reading() -> TranscriptReading { end?.reading() ?? parser.reading() }
    }

    private enum News: Sendable {
        case file(FileAppend)
        case fileGone
        case whole(TranscriptParser)
    }

    static let shortestReadFromItsEnd: UInt64 = 2 << 20
    static let firstBytes: UInt64 = 1 << 20
    static let mostBytes: UInt64 = 8 << 20
    static let fewestItems = 20

    let file: URL
    let follower: any FileFollower

    func readings() -> AsyncThrowingStream<TranscriptReading, any Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let follow = Task {
                do {
                    try await read { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in follow.cancel() }
        }
    }

    private func read(_ tell: (TranscriptReading) -> Void) async throws {
        if var end = try endWithEnoughToShow() {
            tell(end.reading())
            try await read(after: end, tell)
        } else {
            var parser = TranscriptParser()
            let offset = try ClaudeSessions.feed(&parser, from: file)
            tell(parser.reading())
            for try await append in follower.appends(to: file, from: offset) {
                parser.take(append)
                tell(parser.reading())
            }
        }
    }

    private func read(after first: End, _ tell: (TranscriptReading) -> Void) async throws {
        let (news, told) = AsyncThrowingStream.makeStream(of: News.self)
        let appends = Task {
            do {
                for try await append in follower.appends(to: file, from: first.end) { told.yield(.file(append)) }
                told.yield(.fileGone)
            } catch {
                told.finish(throwing: error)
            }
        }
        let whole = Task {
            do {
                told.yield(.whole(try wholeParser(upTo: first)))
            } catch {
                if !Task.isCancelled { told.finish(throwing: error) }
            }
        }
        defer {
            appends.cancel()
            whole.cancel()
        }
        var progress = Progress(end: first)
        var isFileGone = false
        for try await each in news {
            switch each {
            case .fileGone: isFileGone = true
            case .file(let append): progress.take(append)
            case .whole(let parser): progress.take(whole: parser)
            }
            if progress.isWhole { whole.cancel() }
            tell(progress.reading())
            if isFileGone, progress.isWhole { return }
        }
    }

    private func wholeParser(upTo end: End) throws -> TranscriptParser {
        var parser = TranscriptParser()
        try ClaudeSessions.feed(&parser, from: file, end: end.start)
        parser.countRecordsFromHere()
        try ClaudeSessions.feed(&parser, from: file, start: end.start, end: end.end)
        parser.buildItemsAhead()
        return parser
    }

    private func endWithEnoughToShow() throws -> End? {
        let path = file.path(percentEncoded: false)
        do throws(TranscriptFile.Failure) {
            let transcript = try TranscriptFile(file)
            let size = try transcript.size()
            var bytes = Self.firstBytes
            while bytes <= Self.mostBytes, size > max(Self.shortestReadFromItsEnd, bytes * 2) {
                guard !Task.isCancelled else { throw TranscriptFile.Failure(reason: "cancelled") }
                let data = try transcript.read(at: size - bytes, count: Int(bytes))
                if let newline = data.firstIndex(of: UInt8(ascii: "\n")) {
                    let skipped = data.distance(from: data.startIndex, to: newline) + 1
                    var parser = TranscriptParser(from: .midway)
                    parser.append(data[(newline + 1)...])
                    let known = parser.items().count
                    if known >= Self.fewestItems || (known > 0 && bytes == Self.mostBytes) {
                        let start = size - bytes + UInt64(skipped)
                        return End(parser: parser, start: start, end: size - bytes + UInt64(data.count))
                    }
                }
                bytes *= 2
            }
            return nil
        } catch {
            throw SessionStoreError.readFailed(path: path, reason: error.reason)
        }
    }
}

extension TranscriptParser {
    fileprivate mutating func buildItemsAhead() { _ = items() }

    fileprivate mutating func take(_ append: FileAppend) {
        switch append {
        case .appended(let data, _): self.append(data)
        case .truncated: self = TranscriptParser()
        }
    }
}
