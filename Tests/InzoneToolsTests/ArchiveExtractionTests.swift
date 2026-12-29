import Foundation
import XCTest
import InzoneCore
@testable import InzoneToolsCore

/// Builders for small, valid cabinet and compound-file images used by the extraction tests.
enum ArchiveFixtures {
    /// A cabinet with one folder; `blocks` are raw CFDATA payloads with their uncompressed sizes.
    /// With `checksums`, each CFDATA block stores its checksum; otherwise zero, meaning none.
    static func cabinet(files: [(name: String, offset: Int, size: Int)], compression: UInt16,
                        blocks: [(payload: [UInt8], uncompressed: Int)], checksums: Bool = false) -> Data {
        var fileTable = [UInt8]()
        for file in files {
            let utf8 = file.name.utf8.contains { $0 >= 0x80 }
            fileTable += le32(file.size) + le32(file.offset) + le16(0) + le16(0) + le16(0) + le16(utf8 ? 0xA0 : 0x20)
            fileTable += Array(file.name.utf8) + [0]
        }
        let headerSize = 36 + 8
        let dataStart = headerSize + fileTable.count
        var dataArea = [UInt8]()
        for block in blocks {
            let sizes = le16(block.payload.count) + le16(block.uncompressed)
            var sum: UInt32 = 0
            if checksums {
                let payload = Data(block.payload)
                sum = Cabinet.checksum(Data(sizes), 0..<4, seed: Cabinet.checksum(payload, 0..<payload.count, seed: 0))
            }
            dataArea += le32(Int(sum)) + sizes + block.payload
        }
        let total = dataStart + dataArea.count
        var header = Array("MSCF".utf8) + le32(0) + le32(total) + le32(0) + le32(headerSize) + le32(0)
        header += [3, 1] + le16(1) + le16(files.count) + le16(0) + le16(0x1234) + le16(0)
        header += le32(dataStart) + le16(blocks.count) + le16(Int(compression))
        return Data(header + fileTable + dataArea)
    }

    /// Stored cabinet holding `contents` in a single folder, split into blocks of at most 32 KiB.
    static func storedCabinet(_ contents: [(String, Data)]) -> Data {
        var offset = 0
        var files = [(name: String, offset: Int, size: Int)]()
        var stream = [UInt8]()
        for (name, data) in contents {
            files.append((name, offset, data.count))
            offset += data.count
            stream += data
        }
        let blocks = stride(from: 0, to: stream.count, by: 32768).map { start in
            (payload: Array(stream[start..<min(start + 32768, stream.count)]), uncompressed: min(32768, stream.count - start))
        }
        return cabinet(files: files, compression: 0, blocks: blocks)
    }

    /// Version 3 compound file with a single root-level stream; the stream must use regular sectors.
    static func compoundFile(streamName: String, content: Data) -> Data {
        precondition(content.count >= 4096)
        let dataSectors = (content.count + 511) / 512
        let sectorCount = 2 + dataSectors
        precondition(sectorCount <= 128)
        var header = [UInt8](repeating: 0, count: 512)
        func put(_ bytes: [UInt8], at offset: Int, in buffer: inout [UInt8]) {
            buffer.replaceSubrange(offset..<(offset + bytes.count), with: bytes)
        }
        put([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1], at: 0, in: &header)
        put(le16(0x3E) + le16(3) + le16(0xFFFE) + le16(9) + le16(6), at: 0x18, in: &header)
        put(le32(1) + le32(1) + le32(0) + le32(4096) + le32(0xFFFF_FFFE) + le32(0) + le32(0xFFFF_FFFE) + le32(0),
            at: 0x2C, in: &header)
        put(le32(0), at: 0x4C, in: &header)
        for index in 1..<109 { put(le32(0xFFFF_FFFF), at: 0x4C + index * 4, in: &header) }

        var fat = [UInt8]()
        fat += le32(0xFFFF_FFFD) + le32(0xFFFF_FFFE)
        for sector in 2..<sectorCount { fat += le32(sector == sectorCount - 1 ? 0xFFFF_FFFE : sector + 1) }
        while fat.count < 512 { fat += le32(0xFFFF_FFFF) }

        func entry(name: [UInt16], type: UInt8, child: Int, start: Int, size: Int) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: 128)
            for (index, unit) in name.enumerated() { put(le16(Int(unit)), at: index * 2, in: &bytes) }
            put(le16((name.count + 1) * 2), at: 0x40, in: &bytes)
            bytes[0x42] = type
            bytes[0x43] = 1
            put(le32(0xFFFF_FFFF) + le32(0xFFFF_FFFF) + le32(child), at: 0x44, in: &bytes)
            put(le32(start) + le32(size), at: 0x74, in: &bytes)
            return bytes
        }
        var directory = entry(name: Array("Root Entry".utf16), type: 5, child: 1, start: 0xFFFF_FFFE, size: 0)
        directory += entry(name: encodeMSIName(streamName), type: 2, child: 0xFFFF_FFFF, start: 2, size: content.count)
        directory += [UInt8](repeating: 0, count: 256)

        var body = [UInt8](content)
        body += [UInt8](repeating: 0, count: dataSectors * 512 - content.count)
        return Data(header + fat + directory + body)
    }

    static func encodeMSIName(_ name: String) -> [UInt16] {
        func index(_ character: UInt8) -> UInt16 {
            switch character {
            case 0x30...0x39: return UInt16(character - 0x30)
            case 0x41...0x5A: return UInt16(character - 0x41 + 10)
            case 0x61...0x7A: return UInt16(character - 0x61 + 36)
            case 0x2E: return 62
            default: return 63
            }
        }
        let bytes = Array(name.utf8)
        var units = [UInt16]()
        var position = 0
        while position < bytes.count {
            if position + 1 < bytes.count {
                units.append(0x3800 + index(bytes[position]) + (index(bytes[position + 1]) << 6))
                position += 2
            } else {
                units.append(0x4800 + index(bytes[position]))
                position += 1
            }
        }
        return units
    }

    static func le16(_ value: Int) -> [UInt8] { [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF)] }
    static func le32(_ value: Int) -> [UInt8] { le16(value & 0xFFFF) + le16(value >> 16 & 0xFFFF) }
}

final class ArchiveExtractionTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("inzone-archive-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func inflate(_ bytes: [UInt8], history: [UInt8] = [], limit: Int = 65536) throws -> [UInt8] {
        var output = history
        try bytes.withUnsafeBufferPointer { _ = try Inflate.decode($0, into: &output, limit: limit) }
        return Array(output.dropFirst(history.count))
    }

    // MARK: - DEFLATE

    func testInflatesFixedHuffmanBlock() throws {
        let compressed: [UInt8] = [0x4B, 0x4C, 0x4A, 0x4E, 0x44, 0x42, 0x0A, 0x19, 0xA9, 0x39, 0x39, 0xF9, 0xC8, 0x24, 0x00]
        XCTAssertEqual(String(decoding: try inflate(compressed), as: UTF8.self), "abcabcabcabcabc hello hello hello")
    }

    func testInflatesDynamicHuffmanBlock() throws {
        let compressed: [UInt8] = [
            0x1D, 0x8C, 0xB1, 0x0D, 0xC0, 0x40, 0x0C, 0x02, 0x57, 0xF1, 0x6A, 0x48, 0xA1, 0xA0, 0x31, 0xD2,
            0x9B, 0xDF, 0x3F, 0x4E, 0x44, 0x05, 0x07, 0x84, 0x26, 0x42, 0xAC, 0x98, 0x22, 0x7D, 0x9C, 0x87,
            0x95, 0xDF, 0xD9, 0xD9, 0x98, 0x42, 0x8C, 0xB4, 0x68, 0x8C, 0x96, 0xA6, 0xB7, 0xAD, 0xF6, 0x44,
            0x36, 0xEA, 0x40, 0x94, 0x6F, 0x25, 0xFA, 0x5E, 0xD8, 0xBB, 0x1D, 0x02, 0x53, 0x93, 0x64, 0x0E, 0x5F,
        ]
        let expected = "teoeateaeaeet eeorotde teet eootaeeeiatoatnieoasitdetneaeinostiooa raieiou ttieaeeeneetseaas stttsre"
        XCTAssertEqual(compressed[0] >> 1 & 3, 2)
        XCTAssertEqual(String(decoding: try inflate(compressed), as: UTF8.self), expected)
    }

    func testInflatesBackReferencesIntoPreviousBlockHistory() throws {
        let history = Array("MSZIP keeps a 32 KiB window across blocks: 01234567890123456789012345678901234567890123456789".utf8)
        let compressed: [UInt8] = [0x23, 0x9D, 0x85, 0xD5, 0x6A, 0x45, 0x00]
        XCTAssertEqual(String(decoding: try inflate(compressed, history: history), as: UTF8.self),
                       "01234567890123456789012345678901234567890123456789 window across blocks!")
        XCTAssertThrowsError(try inflate(compressed), "A distance before the window must be rejected")
    }

    func testInflatesStoredBlockAndRejectsCorruption() throws {
        let stored: [UInt8] = [0x01, 0x05, 0x00, 0xFA, 0xFF] + Array("hello".utf8)
        XCTAssertEqual(try inflate(stored), Array("hello".utf8))
        XCTAssertThrowsError(try inflate([0x01, 0x05, 0x00, 0xFA, 0xFE] + Array("hello".utf8)))
        XCTAssertThrowsError(try inflate(Array(stored.prefix(7))))
        XCTAssertThrowsError(try inflate([0x07]), "Reserved block type")
        XCTAssertThrowsError(try inflate(stored, limit: 4), "Output beyond the frame limit")
    }

    // MARK: - Cabinet

    func testExtractsStoredCabinetAcrossBlocks() throws {
        let large = Data((0..<40000).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        let cabinet = directory.appendingPathComponent("stored.cab")
        try ArchiveFixtures.storedCabinet([("control.yaml", Data("mode: test\n".utf8)), ("big.bin", large),
                                           ("empty.txt", Data())]).write(to: cabinet)
        let output = directory.appendingPathComponent("out")
        try Cabinet.extract(cabinet, to: output)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: output.path).sorted(),
                       ["big.bin", "control.yaml", "empty.txt"])
        XCTAssertEqual(try Data(contentsOf: output.appendingPathComponent("big.bin")), large)
        XCTAssertEqual(try Data(contentsOf: output.appendingPathComponent("control.yaml")), Data("mode: test\n".utf8))
        XCTAssertEqual(try Data(contentsOf: output.appendingPathComponent("empty.txt")), Data())
        XCTAssertThrowsError(try Cabinet.extract(cabinet, to: output), "Existing output directories are not reused")
    }

    func testExtractsMSZIPBlocksSharingTheWindow() throws {
        let first = Array("MSZIP keeps a 32 KiB window across blocks: 01234567890123456789012345678901234567890123456789".utf8)
        let second = Array("01234567890123456789012345678901234567890123456789 window across blocks!".utf8)
        let storedFirst: [UInt8] = [0x01] + ArchiveFixtures.le16(first.count) + ArchiveFixtures.le16(first.count ^ 0xFFFF) + first
        let blocks = [(payload: Array("CK".utf8) + storedFirst, uncompressed: first.count),
                      (payload: Array("CK".utf8) + [0x23, 0x9D, 0x85, 0xD5, 0x6A, 0x45, 0x00], uncompressed: second.count)]
        let files = [(name: "a.txt", offset: 0, size: 20), (name: "b.txt", offset: 20, size: first.count + second.count - 20)]
        let cabinet = directory.appendingPathComponent("mszip.cab")
        try ArchiveFixtures.cabinet(files: files, compression: 1, blocks: blocks).write(to: cabinet)
        let output = directory.appendingPathComponent("out")
        try Cabinet.extract(cabinet, to: output)
        let joined = try Data(contentsOf: output.appendingPathComponent("a.txt")) + Data(contentsOf: output.appendingPathComponent("b.txt"))
        XCTAssertEqual(Array(joined), first + second)
    }

    func testRejectsUnsafeNamesAndUnsupportedCabinets() throws {
        for name in ["../escape", "dir/file", "dir\\file", "..", "", "bad\u{1}name"] {
            let data = ArchiveFixtures.cabinet(files: [(name: name, offset: 0, size: 1)], compression: 0,
                                               blocks: [(payload: [0x41], uncompressed: 1)])
            XCTAssertThrowsError(try Cabinet.parse(data), name)
        }
        let duplicate = ArchiveFixtures.cabinet(files: [(name: "a", offset: 0, size: 1), (name: "a", offset: 1, size: 1)],
                                                compression: 0, blocks: [(payload: [0x41, 0x42], uncompressed: 2)])
        XCTAssertThrowsError(try Cabinet.parse(duplicate))
        let lzx = ArchiveFixtures.cabinet(files: [(name: "a", offset: 0, size: 1)], compression: 3,
                                          blocks: [(payload: [0x41], uncompressed: 1)])
        let cabinet = directory.appendingPathComponent("lzx.cab")
        try lzx.write(to: cabinet)
        XCTAssertThrowsError(try Cabinet.extract(cabinet, to: directory.appendingPathComponent("lzx"))) { error in
            XCTAssertTrue(error.localizedDescription.contains("unsupported compression"))
        }
        let truncated = ArchiveFixtures.cabinet(files: [(name: "a", offset: 0, size: 5)], compression: 0,
                                                blocks: [(payload: [0x41], uncompressed: 1)])
        try truncated.write(to: cabinet)
        XCTAssertThrowsError(try Cabinet.extract(cabinet, to: directory.appendingPathComponent("short")))
        XCTAssertThrowsError(try Cabinet.parse(Data("MSCF".utf8) + Data(repeating: 0, count: 40)))
    }

    func testRejectsOverlappingFilesAndOversizedCabinets() throws {
        let overlapping = ArchiveFixtures.cabinet(files: [(name: "a", offset: 0, size: 2), (name: "b", offset: 1, size: 2)],
                                                  compression: 0, blocks: [(payload: [1, 2, 3], uncompressed: 3)])
        XCTAssertThrowsError(try Cabinet.parse(overlapping)) { error in
            XCTAssertTrue(error.localizedDescription.contains("overlaps"))
        }
        let crowded = ArchiveFixtures.cabinet(
            files: (0...Cabinet.maximumFileCount).map { (name: "f\($0)", offset: 0, size: 0) },
            compression: 0, blocks: [(payload: [0], uncompressed: 1)]
        )
        XCTAssertThrowsError(try Cabinet.parse(crowded)) { error in
            XCTAssertTrue(error.localizedDescription.contains("too many files"))
        }
        let huge = ArchiveFixtures.cabinet(files: [(name: "a", offset: 0, size: 0xFFFF_FFFF)], compression: 0,
                                           blocks: [(payload: [0], uncompressed: 1)])
        XCTAssertThrowsError(try Cabinet.parse(huge)) { error in
            XCTAssertTrue(error.localizedDescription.contains("size limit"))
        }
    }

    func testEscapesControlCharactersInCabinetNames() throws {
        let name = "a\u{202E}b"
        let duplicate = ArchiveFixtures.cabinet(files: [(name: name, offset: 0, size: 1), (name: name, offset: 1, size: 1)],
                                                compression: 0, blocks: [(payload: [0x41, 0x42], uncompressed: 2)])
        XCTAssertThrowsError(try Cabinet.parse(duplicate)) { error in
            XCTAssertFalse(error.localizedDescription.contains("\u{202E}"))
            XCTAssertTrue(error.localizedDescription.contains("a\\u{202E}b"))
        }
    }

    func testVerifiesStoredBlockChecksums() throws {
        let contents = Array("checksummed cabinet data".utf8)
        let files = [(name: "a.txt", offset: 0, size: contents.count)]
        var data = ArchiveFixtures.cabinet(files: files, compression: 0, blocks: [(payload: contents, uncompressed: contents.count)],
                                           checksums: true)
        let cabinet = directory.appendingPathComponent("sum.cab")
        try data.write(to: cabinet)
        try Cabinet.extract(cabinet, to: directory.appendingPathComponent("good"))
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("good/a.txt")), Data(contents))
        data[data.count - 1] ^= 0x01
        try data.write(to: cabinet)
        XCTAssertThrowsError(try Cabinet.extract(cabinet, to: directory.appendingPathComponent("bad"))) { error in
            XCTAssertTrue(error.localizedDescription.contains("checksum"))
        }
    }

    /// Thousands of small files in one block are written one at a time, below a low descriptor limit.
    func testExtractsManySmallFilesWithOneOpenDescriptor() throws {
        let contents = (0..<1000).map { ("file\($0).bin", Data([UInt8(truncatingIfNeeded: $0)])) }
        let cabinet = directory.appendingPathComponent("many.cab")
        try ArchiveFixtures.storedCabinet(contents).write(to: cabinet)
        var original = rlimit()
        XCTAssertEqual(getrlimit(Int32(RLIMIT_NOFILE.rawValue), &original), 0)
        var limited = original
        limited.rlim_cur = 256
        XCTAssertEqual(setrlimit(Int32(RLIMIT_NOFILE.rawValue), &limited), 0)
        defer { _ = setrlimit(Int32(RLIMIT_NOFILE.rawValue), &original) }
        let output = directory.appendingPathComponent("many")
        try Cabinet.extract(cabinet, to: output)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: output.path).count, 1000)
        XCTAssertEqual(try Data(contentsOf: output.appendingPathComponent("file999.bin")), Data([UInt8(truncatingIfNeeded: 999)]))
    }

    // MARK: - Compound file

    func testRejectsCyclicDIFATAndRepeatedFATSectors() throws {
        let base = [UInt8](ArchiveFixtures.compoundFile(streamName: "Data1.cab", content: Data(repeating: 0x41, count: 4096)))
        func put(_ value: [UInt8], at offset: Int, in bytes: inout [UInt8]) {
            bytes.replaceSubrange(offset..<(offset + value.count), with: value)
        }
        // A DIFAT sector of free entries whose next-sector pointer is itself.
        var cyclic = base
        let sector = cyclic.count / 512 - 1
        cyclic += [UInt8](repeating: 0xFF, count: 508) + ArchiveFixtures.le32(sector)
        put(ArchiveFixtures.le32(2), at: 0x2C, in: &cyclic)
        put(ArchiveFixtures.le32(sector) + ArchiveFixtures.le32(1), at: 0x44, in: &cyclic)
        XCTAssertThrowsError(try CompoundFile(data: Data(cyclic))) { error in
            XCTAssertTrue(error.localizedDescription.contains("DIFAT"))
        }
        // The same FAT sector listed twice.
        var repeated = base
        put(ArchiveFixtures.le32(2), at: 0x2C, in: &repeated)
        put(ArchiveFixtures.le32(0), at: 0x50, in: &repeated)
        XCTAssertThrowsError(try CompoundFile(data: Data(repeated))) { error in
            XCTAssertTrue(error.localizedDescription.contains("twice"))
        }
    }

    func testDecodesMSIStreamNames() {
        XCTAssertEqual(CompoundFile.decodeMSIName(ArchiveFixtures.encodeMSIName("Data1.cab")), "Data1.cab")
        XCTAssertEqual(CompoundFile.decodeMSIName([0x4840] + ArchiveFixtures.encodeMSIName("_Tables")), "!_Tables")
        XCTAssertEqual(CompoundFile.decodeMSIName(Array("\u{5}SummaryInformation".utf16)), "\u{5}SummaryInformation")
    }

    func testExtractsCabinetStreamFromCompoundFile() throws {
        let cabinetData = ArchiveFixtures.storedCabinet([("inzonehub.dll", Data(repeating: 0x5A, count: 5000))])
        let msi = directory.appendingPathComponent("fixture.msi")
        try ArchiveFixtures.compoundFile(streamName: "Data1.cab", content: cabinetData).write(to: msi)
        let package = try CompoundFile(contentsOf: msi)
        XCTAssertEqual(package.entries.map(\.name), ["Root Entry", "Data1.cab"])
        let extracted = directory.appendingPathComponent("Data1.cab")
        try package.extractStream(named: "Data1.cab", to: extracted)
        XCTAssertEqual(try Data(contentsOf: extracted), cabinetData)
        XCTAssertThrowsError(try package.extractStream(named: "Data2.cab", to: directory.appendingPathComponent("missing")))
        XCTAssertThrowsError(try CompoundFile(data: Data(repeating: 0, count: 1024)))
    }

    /// Extracts the real pinned installer, when present, and checks every pinned payload digest.
    func testExtractsPinnedInstallerPayload() throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let catalog = try InstallerCatalog.load(repository.appendingPathComponent("evidence/installer.json"))
        let metadata = catalog.current
        let installer = repository.appendingPathComponent("downloads/INZONEHub_Setup_\(metadata.version).exe")
        guard FileManager.default.fileExists(atPath: installer.path) else {
            throw XCTSkip("Run make fetch to download the pinned installer.")
        }
        let msi = directory.appendingPathComponent("INZONEHub.msi")
        try AssetFetcher.extractMSI(installer: installer, destination: msi, offset: metadata.msi.offset, size: metadata.msi.size)
        let cabinet = directory.appendingPathComponent("Data1.cab")
        try CompoundFile(contentsOf: msi).extractStream(named: "Data1.cab", to: cabinet)
        let payload = directory.appendingPathComponent("payload")
        try Cabinet.extract(cabinet, to: payload)
        for (name, pin) in metadata.payload {
            let data = try Data(contentsOf: payload.appendingPathComponent(name))
            XCTAssertEqual(Int64(data.count), pin.size, name)
            XCTAssertEqual(Digests.sha256(data), pin.sha256, name)
        }
    }
}
