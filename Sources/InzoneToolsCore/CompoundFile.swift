import Foundation
import InzoneCore

/// Read-only Compound File Binary ([MS-CFB]) reader for Windows Installer packages.
///
/// It only locates and copies regular streams, which is enough to take the embedded
/// cabinet out of an MSI without running Windows code.
struct CompoundFile {
    struct Entry {
        let name: String
        let type: UInt8
        let startSector: UInt32
        let size: UInt64
    }

    private static let endOfChain: UInt32 = 0xFFFF_FFFE
    private static let freeSector: UInt32 = 0xFFFF_FFFF

    private let data: Data
    private let sectorShift: Int
    private let fat: [UInt32]
    private let miniStreamCutoff: UInt64
    let entries: [Entry]

    init(contentsOf url: URL) throws {
        // Read into memory rather than mapped: a file truncated while mapped raises SIGBUS.
        try self.init(data: Data(contentsOf: url))
    }

    init(data: Data) throws {
        self.data = data
        guard data.count >= 512, Self.u64(data, 0) == 0xE11A_B1A1_E011_CFD0 else {
            throw Self.invalid("missing compound file signature")
        }
        guard Self.u16(data, 0x1C) == 0xFFFE else { throw Self.invalid("unsupported byte order") }
        let shift = Int(Self.u16(data, 0x1E))
        guard (Self.u16(data, 0x1A) == 3 && shift == 9) || (Self.u16(data, 0x1A) == 4 && shift == 12) else {
            throw Self.invalid("unsupported version or sector size")
        }
        sectorShift = shift
        miniStreamCutoff = UInt64(Self.u32(data, 0x38))
        let sectorSize = 1 << shift
        let entriesPerSector = sectorSize / 4
        let maximumSectors = data.count >> shift

        // The DIFAT lists FAT sectors: 109 entries in the header, then chained DIFAT sectors. The chain
        // is followed only until it lists every FAT sector, and a sector seen twice ends it as invalid.
        let fatCount = Int(Self.u32(data, 0x2C))
        guard fatCount <= maximumSectors else { throw Self.invalid("FAT is incomplete") }
        func isSector(_ value: UInt32) -> Bool { value != Self.freeSector && value != Self.endOfChain }
        var listed = (0..<109).map { Self.u32(data, 0x4C + $0 * 4) }.filter(isSector)
        var difat = Self.u32(data, 0x44)
        var visited = Set<UInt32>()
        while listed.count < fatCount, isSector(difat) {
            guard visited.insert(difat).inserted, let base = Self.offset(difat, shift: shift, count: data.count) else {
                throw Self.invalid("invalid DIFAT chain")
            }
            listed += (0..<(entriesPerSector - 1)).map { Self.u32(data, base + $0 * 4) }.filter(isSector)
            difat = Self.u32(data, base + (entriesPerSector - 1) * 4)
        }
        guard listed.count >= fatCount else { throw Self.invalid("FAT is incomplete") }
        guard Set(listed.prefix(fatCount)).count == fatCount else { throw Self.invalid("FAT sector listed twice") }
        var fat = [UInt32]()
        fat.reserveCapacity(fatCount * entriesPerSector)
        for sector in listed.prefix(fatCount) {
            guard let base = Self.offset(sector, shift: shift, count: data.count) else { throw Self.invalid("FAT sector outside file") }
            for index in 0..<entriesPerSector { fat.append(Self.u32(data, base + index * 4)) }
        }
        self.fat = fat

        let directory = try Self.chain(start: Self.u32(data, 0x30), fat: fat, limit: maximumSectors)
        var entries = [Entry]()
        for sector in directory {
            guard let base = Self.offset(sector, shift: shift, count: data.count) else {
                throw Self.invalid("directory sector outside file")
            }
            for slot in 0..<(sectorSize / 128) {
                let entry = base + slot * 128
                let type = data[data.startIndex + entry + 0x42]
                guard type != 0 else { continue }
                let nameLength = min(Int(Self.u16(data, entry + 0x40)), 64)
                var units = [UInt16]()
                for index in stride(from: 0, to: max(nameLength - 2, 0), by: 2) { units.append(Self.u16(data, entry + index)) }
                let size = Self.u16(data, 0x1A) == 3 ? UInt64(Self.u32(data, entry + 0x78)) : Self.u64(data, entry + 0x78)
                entries.append(Entry(name: Self.decodeMSIName(units), type: type,
                                     startSector: Self.u32(data, entry + 0x74), size: size))
            }
        }
        self.entries = entries
    }

    /// Copies the regular stream named `name` (after MSI name decoding) to `destination`.
    func extractStream(named name: String, to destination: URL) throws {
        let matches = entries.filter { $0.type == 2 && $0.name == name }
        guard matches.count == 1, let entry = matches.first else {
            throw InzoneError.message("Expected exactly one \(name) stream in the INZONE Hub MSI.")
        }
        guard entry.size >= miniStreamCutoff else { throw Self.invalid("\(name) is stored in the mini stream") }
        let sectors = try Self.chain(start: entry.startSector, fat: fat, limit: data.count >> sectorShift)
        let sectorSize = 1 << sectorShift
        guard UInt64(sectors.count) * UInt64(sectorSize) >= entry.size else { throw Self.invalid("\(name) stream is truncated") }
        let staged = try AtomicFile.stage(for: destination)
        var remaining = Int(entry.size)
        for sector in sectors where remaining > 0 {
            guard let base = Self.offset(sector, shift: sectorShift, count: data.count) else {
                throw Self.invalid("stream sector outside file")
            }
            let length = min(sectorSize, remaining)
            try staged.fileHandle.write(contentsOf: data[(data.startIndex + base)..<(data.startIndex + base + length)])
            remaining -= length
        }
        try staged.fileHandle.synchronize()
        try staged.publish()
    }

    // MARK: - MSI stream names

    /// Windows Installer packs stream names into CJK code points; see `msi.dll` stream name encoding.
    static func decodeMSIName(_ units: [UInt16]) -> String {
        func character(_ value: UInt16) -> Character {
            let scalar: UInt8
            switch value {
            case 0..<10: scalar = UInt8(value) + 0x30
            case 10..<36: scalar = UInt8(value - 10) + 0x41
            case 36..<62: scalar = UInt8(value - 36) + 0x61
            case 62: scalar = 0x2E
            default: scalar = 0x5F
            }
            return Character(Unicode.Scalar(scalar))
        }
        var result = ""
        for unit in units {
            switch unit {
            case 0x3800..<0x4800:
                let value = unit - 0x3800
                result.append(character(value & 0x3F))
                result.append(character(value >> 6))
            case 0x4800..<0x4840:
                result.append(character(unit - 0x4800))
            case 0x4840:
                result.append("!")
            default:
                result.append(Unicode.Scalar(unit).map(Character.init) ?? "\u{FFFD}")
            }
        }
        return result
    }

    // MARK: - Primitives

    private static func chain(start: UInt32, fat: [UInt32], limit: Int) throws -> [UInt32] {
        var sectors = [UInt32]()
        var sector = start
        while sector != endOfChain {
            guard Int(sector) < fat.count, sectors.count < limit else { throw invalid("invalid sector chain") }
            sectors.append(sector)
            sector = fat[Int(sector)]
        }
        return sectors
    }

    private static func offset(_ sector: UInt32, shift: Int, count: Int) -> Int? {
        guard sector < 0xFFFF_FFFA else { return nil }
        let base = (Int(sector) + 1) << shift
        return base + (1 << shift) <= count ? base : nil
    }

    private static func u16(_ data: Data, _ offset: Int) -> UInt16 {
        let start = data.startIndex + offset
        return UInt16(data[start]) | UInt16(data[start + 1]) << 8
    }

    private static func u32(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(u16(data, offset)) | UInt32(u16(data, offset + 2)) << 16
    }

    private static func u64(_ data: Data, _ offset: Int) -> UInt64 {
        UInt64(u32(data, offset)) | UInt64(u32(data, offset + 4)) << 32
    }

    private static func invalid(_ detail: String) -> InzoneError {
        InzoneError.message("Unexpected INZONE Hub MSI structure: \(detail).")
    }
}
