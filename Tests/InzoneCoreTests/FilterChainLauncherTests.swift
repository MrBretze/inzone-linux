import Foundation
import XCTest
@testable import InzoneCore

final class FilterChainLauncherTests: XCTestCase {
    private let defaults = ["-c", "filter-chain.conf"]
    private let corePath = "/sys/bus/event_source/devices/cpu_core/cpus"
    private let atomPath = "/sys/bus/event_source/devices/cpu_atom/cpus"
    private let onlinePath = "/sys/devices/system/cpu/online"
    private let statusPath = "/proc/thread-self/status"
    private let infoPath = "/proc/cpuinfo"

    private var hybrid: [String: String] {
        [
            infoPath: "processor\t: 0\nvendor_id\t: GenuineIntel\n",
            corePath: "2-3,6,12-14\n", atomPath: "0-1,4-5,7-11\n",
            onlinePath: "0-13\n",
            statusPath: "Name:\tinzone-profile\nCpus_allowed_list:\t0-6,10-12\n",
        ]
    }

    private func arguments(_ files: [String: String]) -> [String] {
        FilterChainLauncher.arguments { path in
            guard let contents = files[path] else { throw CocoaError(.fileReadNoSuchFile) }
            return contents
        }
    }

    func testOnlyAllowedOnlinePerformanceCPUsArePassedToPipeWire() {
        XCTAssertEqual(arguments(hybrid), defaults + ["-P", "{ thread.affinity = [ 2,3,6,12 ] }"])
        var files = hybrid
        files[statusPath] = "Cpus_allowed_list: 6"
        XCTAssertEqual(arguments(files), defaults + ["-P", "{ thread.affinity = [ 6 ] }"])
        files[statusPath] = "Cpus_allowed_list: 0-1,4-5"
        XCTAssertEqual(arguments(files), defaults)
    }

    func testOtherVendorsNeverReadTopologyOrSetAffinity() {
        for cpuInfo in ["vendor_id : AuthenticAMD", "CPU architecture: 8", "vendor_id: GenuineIntelX", ""] {
            let options = FilterChainLauncher.arguments { path in
                XCTAssertEqual(path, self.infoPath)
                return cpuInfo
            }
            XCTAssertEqual(options, defaults)
        }
    }

    func testMissingOrAmbiguousHybridTopologyLeavesDefaultScheduling() {
        for path in hybrid.keys {
            var files = hybrid
            files.removeValue(forKey: path)
            XCTAssertEqual(arguments(files), defaults, path)
        }
        var files = hybrid
        files[atomPath] = "3,8"
        XCTAssertEqual(arguments(files), defaults)
        files[atomPath] = "15-20"
        XCTAssertEqual(arguments(files), defaults)
        files[atomPath] = ""
        XCTAssertEqual(arguments(files), defaults)
        files = hybrid
        files[statusPath] = "Cpus_allowed: 0000000f"
        XCTAssertEqual(arguments(files), defaults)
    }

    func testMalformedCPUListsNeverBecomePipeWireArguments() {
        for text in ["", " ", "-1", "2-1", "2,", "2,,6", "2-3-4", "2-x", "3,5]", "2-999999999999999999999"] {
            var files = hybrid
            files[corePath] = text
            XCTAssertEqual(arguments(files), defaults, text)
        }
    }
}
