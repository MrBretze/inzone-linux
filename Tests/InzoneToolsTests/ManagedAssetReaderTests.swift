import Foundation
import XCTest
import InzoneCore
@testable import InzoneToolsCore

final class ManagedAssetReaderTests: XCTestCase {
    private var repository: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    func testDecimalTextKeepsScaleAndSign() {
        typealias Constant = ManagedAssetReader.DecimalConstant
        XCTAssertEqual(Constant(magnitude: [100_096_228, 0, 0], negative: false, scale: 8).text, "1.00096228")
        XCTAssertEqual(Constant(magnitude: [199_933_741, 0, 0], negative: true, scale: 8).text, "-1.99933741")
        XCTAssertEqual(Constant(magnitude: [320, 0, 0], negative: false, scale: 2).text, "3.20")
        XCTAssertEqual(Constant(magnitude: [5, 0, 0], negative: false, scale: 3).text, "0.005")
        XCTAssertEqual(Constant.integer(-12).text, "-12")
        XCTAssertEqual(Constant(magnitude: [0, 0, 1], negative: false, scale: 0).text, "18446744073709551616")
    }

    func testDecodesOperandsAndBranchTargets() throws {
        // ldc.i4.s -3; ldc.i4 300; br.s +0; switch (2) [+1, -1]; ldarg.0; ret
        let code: [UInt8] = [0x1F, 0xFD, 0x20, 0x2C, 0x01, 0x00, 0x00, 0x2B, 0x00,
                             0x45, 0x02, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0x02, 0x2A]
        let instructions = try ManagedAssembly.decode(code)
        XCTAssertEqual(instructions.map(\.opcode), [0x1F, 0x20, 0x2B, 0x45, 0x02, 0x2A])
        XCTAssertEqual(instructions[0].integerConstant, -3)
        XCTAssertEqual(instructions[1].integerConstant, 300)
        guard case .branch(9) = instructions[2].operand, case .switchTargets(let targets) = instructions[3].operand else {
            return XCTFail("Unexpected operands: \(instructions)")
        }
        XCTAssertEqual(targets, [23, 21])
        XCTAssertThrowsError(try ManagedAssembly.decode([0x24]))
        XCTAssertThrowsError(try ManagedAssembly.decode([0x20, 0x01]))
    }

    func testRejectsNonManagedImages() {
        XCTAssertThrowsError(try ManagedAssembly(bytes: []))
        XCTAssertThrowsError(try ManagedAssembly(bytes: [UInt8](repeating: 0, count: 512)))
    }

    func testEightByteConstantsKeepTheirSign() throws {
        let minusOne = try ManagedAssembly.decode([0x21] + [UInt8](repeating: 0xFF, count: 8))
        XCTAssertEqual(minusOne.first?.integerConstant, -1)
        let minimum = try ManagedAssembly.decode([0x21, 0, 0, 0, 0, 0, 0, 0, 0x80])
        XCTAssertEqual(minimum.first?.integerConstant, Int64.min)
        let maximum = try ManagedAssembly.decode([0x21, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x7F])
        XCTAssertEqual(maximum.first?.integerConstant, Int64.max)
    }

    // MARK: - Malformed images

    private func le16(_ value: Int) -> [UInt8] { [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF)] }
    private func le32(_ value: Int) -> [UInt8] { le16(value & 0xFFFF) + le16(value >> 16 & 0xFFFF) }

    /// The 24-byte `#~` header with no heap size flags.
    private func tablesHeader(valid: Int) -> [UInt8] {
        [0, 0, 0, 0, 2, 0, 0, 1] + le32(valid) + le32(0) + le32(0) + le32(0)
    }

    /// `#~` with one MethodDef row whose body starts at `rva`.
    private func methodTable(rva: Int) -> [UInt8] {
        tablesHeader(valid: 1 << 6) + le32(1) + le32(rva) + le16(0) + le16(0) + le16(0) + le16(0) + le16(1)
    }

    /// Offset of the bytes after `#~` in the section, which starts at RVA 0x2000.
    private func trailingRVA(tablesCount: Int) -> Int { 0x2000 + 72 + 80 + tablesCount }

    /// Minimal PE32 image: one section with a CLI header, a metadata root with #Strings, #Blob and
    /// `tables` as #~, then `trailing` bytes. The image ends with the section.
    private func image(tables: [UInt8], trailing: [UInt8] = [], directories: Int = 16) -> [UInt8] {
        let sectionSize = 72 + 80 + tables.count + trailing.count
        var bytes = [UInt8](repeating: 0, count: 0x200)
        func put(_ value: [UInt8], at offset: Int) { bytes.replaceSubrange(offset..<(offset + value.count), with: value) }
        put([0x4D, 0x5A], at: 0)
        put(le32(0x40), at: 0x3C)
        put([0x50, 0x45, 0, 0], at: 0x40)
        put(le16(0x14C) + le16(1), at: 0x44)
        put(le16(224), at: 0x44 + 16)
        let optional = 0x58
        put(le16(0x10B), at: optional)
        put(le32(directories), at: optional + 92)
        put(le32(0x2000) + le32(72), at: optional + 96 + 14 * 8)
        put(le32(sectionSize) + le32(0x2000) + le32(sectionSize) + le32(0x200), at: optional + 224 + 8)
        var section = le32(72) + le16(2) + le16(5) + le32(0x2000 + 72) + le32(80 + tables.count)
        section += [UInt8](repeating: 0, count: 72 - section.count)
        // Metadata root: signature, versions, reserved, version string, flags, three stream headers.
        section += le32(0x424A_5342) + le16(1) + le16(1) + le32(0) + le32(4) + Array("v4\0\0".utf8) + le16(0) + le16(3)
        section += le32(80) + le32(tables.count) + Array("#~\0\0".utf8)
        section += le32(72) + le32(4) + Array("#Strings\0\0\0\0".utf8)
        section += le32(76) + le32(4) + Array("#Blob\0\0\0".utf8)
        section += [0, 0, 0, 0] + [0, 0, 0, 0] + tables + trailing
        return bytes + section
    }

    func testFixtureImageIsAManagedAssembly() throws {
        XCTAssertNoThrow(try ManagedAssembly(bytes: image(tables: tablesHeader(valid: 0))))
        let tables = methodTable(rva: trailingRVA(tablesCount: 42))
        // Fat header: 3 dwords, MaxStack 1, CodeSize 1, no locals; then ret.
        let body: [UInt8] = [0x03, 0x30] + le16(1) + le32(1) + le32(0) + [0x2A]
        let assembly = try ManagedAssembly(bytes: image(tables: tables, trailing: body))
        XCTAssertEqual(try assembly.instructions(ofMethod: 1).map(\.opcode), [0x2A])
    }

    func testRejectsTruncatedMetadataTableStream() {
        let header = tablesHeader(valid: 0)
        for length in 0..<header.count {
            XCTAssertThrowsError(try ManagedAssembly(bytes: image(tables: Array(header.prefix(length)))), "length \(length)")
        }
        // Row counts announced by Valid must lie inside the stream.
        XCTAssertThrowsError(try ManagedAssembly(bytes: image(tables: tablesHeader(valid: 1 << 6))))
    }

    func testRequiresTheCLIHeaderDataDirectory() {
        XCTAssertThrowsError(try ManagedAssembly(bytes: image(tables: tablesHeader(valid: 0), directories: 14)))
    }

    func testRejectsFatMethodHeadersOutsideTheImage() throws {
        let tables = methodTable(rva: trailingRVA(tablesCount: 42))
        XCTAssertEqual(tables.count, 42)
        // A fat header flag on the last byte of the image.
        let last = try ManagedAssembly(bytes: image(tables: tables, trailing: [0x03]))
        XCTAssertThrowsError(try last.instructions(ofMethod: 1))
        // A fat header that claims to be one dword long.
        let short = try ManagedAssembly(bytes: image(tables: tables, trailing: [0x03, 0x10] + le16(1) + le32(1) + le32(0) + [0x2A]))
        XCTAssertThrowsError(try short.instructions(ofMethod: 1))
    }

    /// Every truncation and single-byte corruption of a small image fails cleanly instead of trapping.
    func testMalformedImagesFailWithoutTrapping() {
        let tables = methodTable(rva: trailingRVA(tablesCount: 42))
        let valid = image(tables: tables, trailing: [0x03, 0x30] + le16(1) + le32(1) + le32(0) + [0x2A])
        func probe(_ bytes: [UInt8]) {
            guard let assembly = try? ManagedAssembly(bytes: bytes) else { return }
            _ = try? assembly.instructions(ofMethod: 1)
            _ = try? assembly.member(0x0600_0001)
        }
        for length in 0..<valid.count { probe(Array(valid.prefix(length))) }
        for index in valid.indices {
            for value: UInt8 in [0x00, 0x7F, 0xFF] where valid[index] != value {
                var corrupted = valid
                corrupted[index] = value
                probe(corrupted)
            }
        }
    }

    /// Compares IL extraction with the former decompiled-source extraction on locally prepared assets.
    func testMatchesDecompiledExtractionOnPreparedAssets() throws {
        let payload = repository.appendingPathComponent("analysis/payload")
        let decompiled = repository.appendingPathComponent("analysis/decompiled")
        let manager = FileManager.default
        guard manager.fileExists(atPath: payload.appendingPathComponent("inzonehub.dll").path),
              manager.fileExists(atPath: decompiled.appendingPathComponent(AssetExport.presetSourceType + ".decompiled.cs").path) else {
            throw XCTSkip("Run make assets to prepare analysis/payload and analysis/decompiled.")
        }
        let directory = manager.temporaryDirectory.appendingPathComponent("inzone-managed-\(UUID().uuidString)")
        let native = directory.appendingPathComponent("native")
        let reference = directory.appendingPathComponent("reference")
        try manager.createDirectory(at: native, withIntermediateDirectories: true)
        try manager.createDirectory(at: reference, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: directory) }

        try AssetExport.equalizerTables(payload: payload, destination: native)
        try AssetExport.presets(payload: payload, destination: native)
        try AssetExport.equalizerTables(payload: payload, decompiled: decompiled, destination: reference)
        try AssetExport.presets(payload: payload, decompiled: decompiled, destination: reference)
        for name in ["sony-eq-tables.json", "sony-presets.json"] {
            XCTAssertEqual(try Data(contentsOf: native.appendingPathComponent(name)),
                           try Data(contentsOf: reference.appendingPathComponent(name)), name)
        }
    }
}
