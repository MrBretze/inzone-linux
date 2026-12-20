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
