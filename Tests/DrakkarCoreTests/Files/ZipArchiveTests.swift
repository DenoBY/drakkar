import Foundation
import Testing

@testable import DrakkarCore

struct ZipArchiveTests {
    private func read(_ archive: Data, _ name: String, limit: Int = 1 << 20) throws -> String {
        var zip = try ZipArchive(archive, unpackLimit: limit)
        let entry = try #require(zip.entry(named: name))
        return String(bytes: try zip.contents(of: entry), encoding: .utf8) ?? ""
    }

    private func failure(_ archive: Data, _ name: String, limit: Int = 1 << 20) -> ZipError? {
        do {
            _ = try read(archive, name, limit: limit)
            return nil
        } catch let error as ZipError {
            return error
        } catch {
            return nil
        }
    }

    @Test("Stored and deflated parts read back; names ignore case and a leading slash")
    func storedAndDeflated() throws {
        var builder = ZipBuilder()
        builder.add("a/stored.txt", "plain text", method: .store)
        builder.add("a/deflated.txt", String(repeating: "deflate me ", count: 200))
        let archive = builder.build()
        #expect(try read(archive, "a/stored.txt") == "plain text")
        #expect(try read(archive, "/A/Deflated.TXT") == String(repeating: "deflate me ", count: 200))
        #expect(
            try ZipArchive(archive, unpackLimit: 1 << 20).entries.map(\.name) == ["a/stored.txt", "a/deflated.txt"]
        )
    }

    @Test("A part written with a data descriptor takes its sizes from the central directory")
    func dataDescriptor() throws {
        var builder = ZipBuilder()
        builder.add("first.txt", String(repeating: "x", count: 5000), descriptor: true)
        builder.add("second.txt", "after the descriptor", method: .store, descriptor: true)
        let archive = builder.build()
        #expect(try read(archive, "first.txt") == String(repeating: "x", count: 5000))
        #expect(try read(archive, "second.txt") == "after the descriptor")
    }

    @Test("ZIP64 sizes and offsets come from the extra field and the ZIP64 end record")
    func zip64() throws {
        var builder = ZipBuilder()
        builder.zip64 = true
        builder.add("one.txt", "first part")
        builder.add("two.txt", "second part", method: .store, descriptor: true)
        let archive = builder.build()
        #expect(try read(archive, "one.txt") == "first part")
        #expect(try read(archive, "two.txt") == "second part")
    }

    @Test(
        "A ZIP64 local header offset far past the end is damaged, not a crash",
        arguments: [UInt64(Int.max), UInt64(Int.max) - 10, UInt64.max]
    )
    func zip64OffsetPastEnd(offset: UInt64) {
        var builder = ZipBuilder()
        builder.zip64 = true
        builder.add("one.txt", "first part")
        var archive = builder.build()
        // The offset is the last value of the part's extra field, before the ZIP64 end record and its locator.
        let field = archive.count - 22 - 20 - 56 - 8
        var bytes = offset.littleEndian
        withUnsafeBytes(of: &bytes) { archive.replaceSubrange(field..<(field + 8), with: $0) }
        #expect(throws: ZipError.damaged("the local header of one.txt is missing")) {
            try ZipArchive(archive, unpackLimit: 1 << 20)
        }
    }

    @Test("A deflated part cut short is damaged, not a shorter part")
    func deflateCutShort() {
        var builder = ZipBuilder()
        let text = (0..<3000).map { "line \($0)\n" }.joined()
        builder.add("cut.xml", text, cut: 40)
        #expect(failure(builder.build(), "cut.xml") == .damaged("cut.xml is cut short"))
    }

    @Test("Bytes that are no deflate stream are damaged")
    func brokenDeflate() {
        var builder = ZipBuilder()
        // A block of the reserved type 3. The system decoder stops on it without an error, so the reason may
        // read as a stream cut short.
        builder.add("broken.xml", Data([0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]), method: .store)
        var archive = builder.build()
        // The method field of the local and central headers: claim the stored bytes are deflated.
        archive[8] = 8
        let central = archive.count - 22 - (46 + "broken.xml".utf8.count)
        archive[central + 10] = 8
        let error = failure(archive, "broken.xml")
        #expect(error == .damaged("broken.xml does not inflate") || error == .damaged("broken.xml is cut short"))
    }

    @Test("What parts unpack to counts against the limit as they inflate, whatever their headers say")
    func unpackLimit() throws {
        var builder = ZipBuilder()
        builder.add("zeros.bin", Data(count: 300_000))
        builder.add("more.bin", Data(count: 300_000))
        var archive = builder.build()
        // Claim the first part unpacks to 10 bytes in the central directory.
        let central = try #require(archive.lastRange(of: Data([0x50, 0x4B, 0x01, 0x02]), in: 0..<archive.count))
        let first = try #require(archive.firstRange(of: Data([0x50, 0x4B, 0x01, 0x02]), in: 0..<central.lowerBound))
        archive.replaceSubrange((first.lowerBound + 24)..<(first.lowerBound + 28), with: [10, 0, 0, 0])
        #expect(failure(archive, "zeros.bin", limit: 100_000) == .tooLarge)

        var zip = try ZipArchive(archive, unpackLimit: 500_000)
        _ = try zip.contents(of: try #require(zip.entry(named: "zeros.bin")))
        #expect(throws: ZipError.tooLarge) { try zip.contents(of: try #require(zip.entry(named: "more.bin"))) }
    }

    @Test("Bytes without an end record are no archive; a directory past the end is damaged")
    func notArchive() {
        #expect(throws: ZipError.notArchive) { try ZipArchive(Data("just some text".utf8), unpackLimit: 1 << 20) }
        var builder = ZipBuilder()
        builder.add("a.txt", "text")
        let archive = builder.build()
        let cut = archive.prefix(30) + archive.suffix(22)
        #expect(throws: ZipError.damaged("its central directory is cut short")) {
            try ZipArchive(Data(cut), unpackLimit: 1 << 20)
        }
    }

    @Test("Another compression method and an encrypted part are not supported")
    func unsupported() {
        var builder = ZipBuilder()
        builder.add("a.txt", "text", method: .store)
        var archive = builder.build()
        let central = archive.count - 22 - (46 + 5)
        archive[central + 10] = 14
        #expect(failure(archive, "a.txt") == .unsupported("a.txt uses compression method 14"))
        archive[central + 10] = 0
        archive[central + 8] = 1
        #expect(failure(archive, "a.txt") == .unsupported("a.txt is encrypted"))
    }
}
