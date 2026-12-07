import Foundation

/// An OLE compound file (CFB): the container of old `.xls` workbooks and of Office files locked with a password.
///
/// Only its directory is read: the names of its streams tell a locked workbook from anything else in the container.
enum CompoundFile {
    /// The eight bytes every compound file starts with.
    static let signature = Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1])

    /// True when `data` starts with the compound file signature.
    static func starts(_ data: Data) -> Bool {
        data.starts(with: signature)
    }

    /// True when the directory has the streams Office writes for a file locked with a password.
    ///
    /// - Parameter data: The bytes of a compound file.
    /// - Returns: `false` also when the directory does not read.
    static func isEncryptedPackage(_ data: Data) -> Bool {
        let names = Set(streamNames(in: data))
        return names.contains("EncryptedPackage") || names.contains("EncryptionInfo")
    }

    private static let freeSector: UInt32 = 0xFFFF_FFFF
    private static let endOfChain: UInt32 = 0xFFFF_FFFE

    /// The names of the entries in the directory, in its order; empty when the file is damaged.
    static func streamNames(in data: Data) -> [String] {
        guard starts(data), let shift = data.littleEndian(UInt16.self, at: 30), shift == 9 || shift == 12,
            let firstDirectory = data.littleEndian(UInt32.self, at: 48)
        else { return [] }
        let sectorSize = 1 << Int(shift)
        let fat = allocationTable(in: data, sectorSize: sectorSize)
        var names: [String] = []
        var sector = firstDirectory
        var visited = Set<UInt32>()
        while sector != endOfChain, sector != freeSector, visited.insert(sector).inserted {
            let start = (Int(sector) + 1) * sectorSize
            guard start + sectorSize <= data.count else { break }
            for entry in stride(from: start, to: start + sectorSize, by: 128) {
                if let name = entryName(in: data, at: entry) { names.append(name) }
            }
            guard Int(sector) < fat.count else { break }
            sector = fat[Int(sector)]
        }
        return names
    }

    /// The file allocation table: for each sector, the next sector of its chain.
    private static func allocationTable(in data: Data, sectorSize: Int) -> [UInt32] {
        var fatSectors: [UInt32] = []
        for slot in 0..<109 {
            guard let sector = data.littleEndian(UInt32.self, at: 76 + slot * 4), sector != freeSector else { break }
            fatSectors.append(sector)
        }
        // Past 109 sectors of the table, the rest are listed in a chain of DIFAT sectors.
        var difat = data.littleEndian(UInt32.self, at: 68) ?? endOfChain
        var visited = Set<UInt32>()
        while difat != endOfChain, difat != freeSector, visited.insert(difat).inserted {
            let start = (Int(difat) + 1) * sectorSize
            let slots = sectorSize / 4 - 1
            guard start + sectorSize <= data.count else { break }
            for slot in 0..<slots {
                if let sector = data.littleEndian(UInt32.self, at: start + slot * 4), sector != freeSector {
                    fatSectors.append(sector)
                }
            }
            difat = data.littleEndian(UInt32.self, at: start + slots * 4) ?? endOfChain
        }
        var table: [UInt32] = []
        for sector in fatSectors {
            let start = (Int(sector) + 1) * sectorSize
            guard start + sectorSize <= data.count else { break }
            for slot in 0..<(sectorSize / 4) {
                table.append(data.littleEndian(UInt32.self, at: start + slot * 4) ?? freeSector)
            }
        }
        return table
    }

    /// The name of a 128-byte directory entry: UTF-16LE, its length in bytes with the terminator at offset 64.
    private static func entryName(in data: Data, at offset: Int) -> String? {
        guard let length = data.littleEndian(UInt16.self, at: offset + 64), length >= 2, length <= 64,
            let type = data.littleEndian(UInt8.self, at: offset + 66), type != 0
        else { return nil }
        let units = (0..<(Int(length) / 2 - 1)).compactMap { data.littleEndian(UInt16.self, at: offset + $0 * 2) }
        return String(decoding: units, as: UTF16.self)
    }
}
