import Foundation
import XCTest
@testable import InzoneCore

final class AudioStackRequirementsTests: XCTestCase {
    func testParsesLinkedVersion() {
        let output = "pipewire\nCompiled with libpipewire 1.6.12\nLinked with libpipewire 1.4.2\n"
        XCTAssertEqual(AudioStackRequirements.linkedVersion(in: output, library: "libpipewire"), [1, 4, 2])
        XCTAssertEqual(AudioStackRequirements.linkedVersion(in: "Compiled with libwireplumber 0.5\n", library: "libwireplumber"), [0, 5, 0])
        XCTAssertNil(AudioStackRequirements.linkedVersion(in: "pipewire\n", library: "libpipewire"))
        XCTAssertNil(AudioStackRequirements.linkedVersion(in: "Linked with libpipewire x.y\n", library: "libpipewire"))
    }

    func testAcceptsSupportedVersions() {
        let runner = VersionRunner(versions: ["pipewire": "1.4.0", "wireplumber": "0.5.18"])
        XCTAssertNil(AudioStackRequirements.problem(runner: runner))
        XCTAssertEqual(runner.calls, [
            ["/usr/bin/env", "LC_ALL=C", "pipewire", "--version"], ["/usr/bin/env", "LC_ALL=C", "wireplumber", "--version"],
        ])
    }

    func testReportsOldOrMissingComponents() throws {
        let old = try XCTUnwrap(AudioStackRequirements.problem(
            runner: VersionRunner(versions: ["pipewire": "1.0.5", "wireplumber": "0.4.17"])))
        XCTAssertTrue(old.contains("PipeWire 1.4 or newer is required; this system has 1.0.5."), old)
        XCTAssertTrue(old.contains("WirePlumber 0.5 or newer is required; this system has 0.4.17."), old)
        let missing = try XCTUnwrap(AudioStackRequirements.problem(runner: VersionRunner(versions: ["pipewire": "1.6.0"])))
        XCTAssertTrue(missing.hasPrefix("WirePlumber 0.5 or newer is required, but WirePlumber is not installed."), missing)
    }

    func testUnreadableVersionsAreNotReported() {
        XCTAssertNil(AudioStackRequirements.problem(runner: VersionRunner(versions: [:], missingStatus: 1)))
    }
}

private final class VersionRunner: CommandRunning, @unchecked Sendable {
    private let versions: [String: String]
    private let missingStatus: Int32
    private(set) var calls: [[String]] = []
    init(versions: [String: String], missingStatus: Int32 = 127) {
        self.versions = versions
        self.missingStatus = missingStatus
    }
    func run(_ arguments: [String], input: Data?, timeout: TimeInterval) throws -> String {
        calls.append(arguments)
        let program = arguments[2]
        guard let version = versions[program] else {
            throw CommandError(arguments: arguments, status: missingStatus, output: "")
        }
        return "\(program)\nCompiled with lib\(program) \(version)\nLinked with lib\(program) \(version)\n"
    }
}
