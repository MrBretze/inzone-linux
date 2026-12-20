import Foundation
import Glibc
import XCTest
@testable import InzoneCore
@testable import InzoneToolsCore

final class BundleInstallerTests: XCTestCase {
    private let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    private final class Recorder: CommandRunning, @unchecked Sendable {
        private let lock = NSLock()
        private var recorded = [([String], Data?)]()
        var failure: (([String]) -> Error?)?

        var commands: [[String]] { lock.withLock { recorded.map(\.0) } }
        var inputs: [Data?] { lock.withLock { recorded.map(\.1) } }

        func run(_ arguments: [String], input: Data?, timeout: TimeInterval) throws -> String {
            lock.withLock { recorded.append((arguments, input)) }
            if let error = failure?(arguments) { throw error }
            return ""
        }
    }

    private struct Fixture {
        let root: URL
        let home: URL

        func bundle(version: String, marker: String = "") throws -> URL {
            let bundle = root.appendingPathComponent("bundle-\(version)-\(UUID().uuidString)")
            let manager = FileManager.default
            for directory in ["bin", "lib", "share/inzone-linux/gui", "share/applications", "share/icons/hicolor/scalable/apps"] {
                try manager.createDirectory(at: bundle.appendingPathComponent(directory), withIntermediateDirectories: true)
            }
            for name in BundleLayout.executables {
                let file = bundle.appendingPathComponent("bin/\(name)")
                try Data("#!/bin/sh\n# \(name) \(version) \(marker)\n".utf8).write(to: file)
                XCTAssertEqual(chmod(file.path, 0o755), 0)
            }
            try Data("library".utf8).write(to: bundle.appendingPathComponent("lib/libExample.so.1.2"))
            try manager.createSymbolicLink(
                atPath: bundle.appendingPathComponent("lib/libExample.so.1").path, withDestinationPath: "libExample.so.1.2"
            )
            try Data("import QtQuick\n".utf8).write(to: bundle.appendingPathComponent("share/inzone-linux/gui/Main.qml"))
            try Data(#"{"format": 1, "name": "inzone-linux", "version": "\#(version)"}"#.utf8)
                .write(to: bundle.appendingPathComponent(BundleLayout.manifestPath))
            try Data("[Desktop Entry]\nType=Application\nName=INZONE Control\nExec=inzone-gui\nIcon=dev.zeroday0619\n".utf8)
                .write(to: bundle.appendingPathComponent(BundleLayout.desktopEntry))
            try Data("<svg/>\n".utf8).write(to: bundle.appendingPathComponent(BundleLayout.icon))
            return bundle
        }

        func installer(
            _ bundle: URL, runner: Recorder, restartAudio: Bool = false, desktopEntry: Bool = true,
            effectiveUserID: uid_t = Glibc.geteuid()
        ) -> BundleInstaller {
            BundleInstaller(
                options: BundleInstallOptions(
                    bundle: bundle, home: home, restartAudio: restartAudio, desktopEntry: desktopEntry
                ),
                runner: runner, effectiveUserID: effectiveUserID, runtimeHome: home, activatesSession: true
            )
        }

        func text(_ relative: String) throws -> String {
            try String(contentsOf: home.appendingPathComponent(relative), encoding: .utf8)
        }

        func link(_ relative: String) throws -> String {
            try FileManager.default.destinationOfSymbolicLink(atPath: home.appendingPathComponent(relative).path)
        }
    }

    private func withFixture(_ body: (Fixture) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("inzone-bundle-test-\(UUID().uuidString)")
        let home = root.appendingPathComponent("home with space", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(Fixture(root: root.resolvingSymlinksInPath(), home: home.resolvingSymlinksInPath()))
    }

    func testInstallsBundleAndDesktopIntegrationUnderHome() throws {
        try withFixture { fixture in
            let runner = Recorder()
            let result = try fixture.installer(try fixture.bundle(version: "0.1.0"), runner: runner).run()
            XCTAssertEqual(result.version, "0.1.0")
            XCTAssertTrue(result.copied)
            XCTAssertNil(result.backup)
            XCTAssertTrue(result.audioRestartNeeded)
            XCTAssertFalse(result.audioRestarted)

            XCTAssertEqual(try fixture.link(".local/lib/inzone-linux/current"), "0.1.0")
            let current = BundleLayout.current(home: fixture.home)
            XCTAssertEqual(try fixture.link(".local/lib/inzone-linux/0.1.0/lib/libExample.so.1"), "libExample.so.1.2")
            XCTAssertTrue(FileManager.default.isExecutableFile(atPath: current.appendingPathComponent("bin/inzone-service").path))
            XCTAssertEqual(try fixture.text(".local/lib/inzone-linux/current/share/inzone-linux/gui/Main.qml"), "import QtQuick\n")
            for name in BundleLayout.launchers {
                XCTAssertEqual(try fixture.link(".local/bin/\(name)"), current.appendingPathComponent("bin/\(name)").path)
            }
            XCTAssertNil(try? fixture.link(".local/bin/inzone-service"))

            let service = current.appendingPathComponent("bin/inzone-service").path
            XCTAssertTrue(try fixture.text(".local/share/dbus-1/services/dev.zeroday0619.service")
                .contains("Exec=\"\(service)\"\nSystemdService=inzone-control.service\n"))
            XCTAssertTrue(try fixture.text(".local/share/systemd/user/inzone-control.service")
                .contains("ExecStart=:\"\(service)\"\n"))
            let desktop = try fixture.text(".local/share/applications/dev.zeroday0619.desktop")
            XCTAssertTrue(desktop.contains("Exec=\"\(current.appendingPathComponent("bin/inzone-gui").path)\"\n"))
            XCTAssertTrue(desktop.contains("Icon=dev.zeroday0619\n"))
            XCTAssertEqual(try fixture.text(".local/share/icons/hicolor/scalable/apps/dev.zeroday0619.svg"), "<svg/>\n")
            for dropIn in BundleInstaller.ladspaDropIns {
                let text = try fixture.text(dropIn)
                XCTAssertTrue(text.contains("[Service]\nEnvironment=LADSPA_PATH=%h/.local/lib/ladspa:/usr/local/lib/ladspa:"))
                XCTAssertTrue(text.contains(":/usr/lib64/ladspa:/usr/lib/ladspa:"))
            }
            XCTAssertEqual(runner.commands.map { Array($0.prefix(3)) }, [
                ["systemctl", "--user", "daemon-reload"], ["busctl", "--user", "call"],
            ])
        }
    }

    func testReinstallingSameBundleChangesNothingOutsideTheCopy() throws {
        try withFixture { fixture in
            let bundle = try fixture.bundle(version: "0.1.0")
            try fixture.installer(bundle, runner: Recorder()).run()
            let runner = Recorder()
            let result = try fixture.installer(bundle, runner: runner, restartAudio: true).run()
            XCTAssertTrue(result.copied)
            XCTAssertEqual(result.changedFiles, [])
            XCTAssertNil(result.backup)
            XCTAssertFalse(result.audioRestartNeeded)
            XCTAssertFalse(result.audioRestarted)
            XCTAssertFalse(runner.commands.contains { $0.contains("restart") })
            let entries = try FileManager.default.contentsOfDirectory(
                atPath: BundleLayout.installRoot(home: fixture.home).path
            ).filter { !$0.hasPrefix(".") || $0.hasPrefix(".stage") || $0.hasPrefix(".current") }
            XCTAssertEqual(Set(entries), ["0.1.0", "current"])
        }
    }

    func testRestartAudioOnlyWhenLadspaDropInChanges() throws {
        try withFixture { fixture in
            let runner = Recorder()
            let result = try fixture.installer(try fixture.bundle(version: "0.1.0"), runner: runner, restartAudio: true).run()
            XCTAssertTrue(result.audioRestarted)
            XCTAssertFalse(result.audioRestartNeeded)
            XCTAssertEqual(runner.commands.last, [
                "systemctl", "--user", "restart", "pipewire.service", "wireplumber.service", "pipewire-pulse.service",
            ])
        }
    }

    func testExistingUserFilesAreBackedUpBeforeReplacement() throws {
        try withFixture { fixture in
            let manager = FileManager.default
            let bin = fixture.home.appendingPathComponent(".local/bin")
            try manager.createDirectory(at: bin, withIntermediateDirectories: true)
            let oldProfile = Data("old inzone-profile".utf8)
            try oldProfile.write(to: bin.appendingPathComponent("inzone-profile"))
            let applications = fixture.home.appendingPathComponent(".local/share/applications")
            try manager.createDirectory(at: applications, withIntermediateDirectories: true)
            let oldDesktop = Data("[Desktop Entry]\nExec=/somewhere/inzone-control\n".utf8)
            try oldDesktop.write(to: applications.appendingPathComponent("dev.zeroday0619.desktop"))

            let result = try fixture.installer(try fixture.bundle(version: "0.1.0"), runner: Recorder()).run()
            let backup = try XCTUnwrap(result.backup)
            XCTAssertTrue(backup.path.hasPrefix(fixture.home.appendingPathComponent(".local/state/inzone-linux/backups/bundle-").path))
            XCTAssertEqual(try Data(contentsOf: backup.appendingPathComponent(".local/bin/inzone-profile")), oldProfile)
            XCTAssertEqual(
                try Data(contentsOf: backup.appendingPathComponent(".local/share/applications/dev.zeroday0619.desktop")), oldDesktop
            )
            XCTAssertNotNil(try? fixture.link(".local/bin/inzone-profile"))
        }
    }

    func testWithoutDesktopEntryLeavesTheMenuToTheAppImageManager() throws {
        try withFixture { fixture in
            let desktop = ".local/share/applications/dev.zeroday0619.desktop"
            let icon = ".local/share/icons/hicolor/scalable/apps/dev.zeroday0619.svg"
            let manager = FileManager.default
            try fixture.installer(try fixture.bundle(version: "0.1.0"), runner: Recorder()).run()
            XCTAssertTrue(manager.fileExists(atPath: fixture.home.appendingPathComponent(desktop).path))

            let result = try fixture.installer(
                try fixture.bundle(version: "0.2.0"), runner: Recorder(), desktopEntry: false
            ).run()
            XCTAssertEqual(Set(result.changedFiles).intersection([desktop, icon]), [desktop, icon])
            XCTAssertFalse(manager.fileExists(atPath: fixture.home.appendingPathComponent(desktop).path))
            XCTAssertFalse(manager.fileExists(atPath: fixture.home.appendingPathComponent(icon).path))
            let backup = try XCTUnwrap(result.backup)
            XCTAssertTrue(manager.fileExists(atPath: backup.appendingPathComponent(desktop).path))
            let current = BundleLayout.current(home: fixture.home)
            for name in BundleLayout.launchers {
                XCTAssertEqual(try fixture.link(".local/bin/\(name)"), current.appendingPathComponent("bin/\(name)").path)
            }
            XCTAssertTrue(manager.fileExists(atPath: fixture.home.appendingPathComponent(".local/share/dbus-1/services/dev.zeroday0619.service").path))
        }
    }

    func testWithoutDesktopEntryKeepsEntriesWrittenByOthers() throws {
        try withFixture { fixture in
            let applications = fixture.home.appendingPathComponent(".local/share/applications")
            try FileManager.default.createDirectory(at: applications, withIntermediateDirectories: true)
            let other = Data("[Desktop Entry]\nExec=/var/home/user/.local/bin/inzone-control\n".utf8)
            try other.write(to: applications.appendingPathComponent("dev.zeroday0619.desktop"))
            let result = try fixture.installer(
                try fixture.bundle(version: "0.1.0"), runner: Recorder(), desktopEntry: false
            ).run()
            XCTAssertFalse(result.changedFiles.contains(".local/share/applications/dev.zeroday0619.desktop"))
            XCTAssertEqual(try Data(contentsOf: applications.appendingPathComponent("dev.zeroday0619.desktop")), other)
        }
    }

    func testUpdateKeepsOnlyCurrentAndPreviousVersions() throws {
        try withFixture { fixture in
            for version in ["0.1.0", "0.2.0", "0.3.0"] {
                try fixture.installer(try fixture.bundle(version: version), runner: Recorder()).run()
            }
            let root = BundleLayout.installRoot(home: fixture.home)
            let versions = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { !$0.hasPrefix(".") }
            XCTAssertEqual(Set(versions), ["0.2.0", "0.3.0", "current"])
            XCTAssertEqual(try fixture.link(".local/lib/inzone-linux/current"), "0.3.0")
            XCTAssertTrue(try fixture.text(".local/lib/inzone-linux/current/bin/inzone-gui").contains("0.3.0"))
        }
    }

    func testReinstallFromInstalledCopyRefreshesIntegrationWithoutCopying() throws {
        try withFixture { fixture in
            try fixture.installer(try fixture.bundle(version: "0.1.0"), runner: Recorder()).run()
            try FileManager.default.removeItem(at: fixture.home.appendingPathComponent(".local/bin/inzone-gui"))
            let installed = BundleLayout.current(home: fixture.home)
            let result = try fixture.installer(installed, runner: Recorder()).run()
            XCTAssertFalse(result.copied)
            XCTAssertEqual(result.changedFiles, [".local/bin/inzone-gui"])
        }
    }

    func testFailedIntegrationRestoresWrittenFilesAndCurrentLink() throws {
        try withFixture { fixture in
            let blocker = fixture.home.appendingPathComponent(".local/share/applications/dev.zeroday0619.desktop")
            try FileManager.default.createDirectory(at: blocker, withIntermediateDirectories: true)
            XCTAssertThrowsError(try fixture.installer(try fixture.bundle(version: "0.1.0"), runner: Recorder()).run()) {
                XCTAssertTrue($0.localizedDescription.contains("not a file or link"), $0.localizedDescription)
            }
            for name in BundleLayout.launchers {
                XCTAssertNil(try? fixture.link(".local/bin/\(name)"))
            }
            XCTAssertFalse(FileManager.default.fileExists(
                atPath: fixture.home.appendingPathComponent(".local/share/dbus-1/services/dev.zeroday0619.service").path
            ))
            XCTAssertNil(try? fixture.link(".local/lib/inzone-linux/current"))
        }
    }

    func testRejectsInvalidBundles() throws {
        try withFixture { fixture in
            let escaping = try fixture.bundle(version: "0.1.0")
            try FileManager.default.createSymbolicLink(
                atPath: escaping.appendingPathComponent("lib/escape").path, withDestinationPath: "../../outside"
            )
            XCTAssertThrowsError(try fixture.installer(escaping, runner: Recorder()).run()) {
                XCTAssertTrue($0.localizedDescription.contains("leaves the bundle"), $0.localizedDescription)
            }

            let absolute = try fixture.bundle(version: "0.1.0")
            try FileManager.default.createSymbolicLink(
                atPath: absolute.appendingPathComponent("lib/absolute").path, withDestinationPath: "/usr/lib"
            )
            XCTAssertThrowsError(try fixture.installer(absolute, runner: Recorder()).run())

            let incomplete = try fixture.bundle(version: "0.1.0")
            try FileManager.default.removeItem(at: incomplete.appendingPathComponent("bin/inzone-service"))
            XCTAssertThrowsError(try fixture.installer(incomplete, runner: Recorder()).run()) {
                XCTAssertTrue($0.localizedDescription.contains("bin/inzone-service"), $0.localizedDescription)
            }

            for version in ["current", "../x", "", ".hidden", "1/2"] {
                let invalid = try fixture.bundle(version: "0.1.0")
                try Data(#"{"format": 1, "name": "inzone-linux", "version": "\#(version)"}"#.utf8)
                    .write(to: invalid.appendingPathComponent(BundleLayout.manifestPath))
                XCTAssertThrowsError(try fixture.installer(invalid, runner: Recorder()).run(), version)
            }

            XCTAssertThrowsError(try fixture.installer(try fixture.bundle(version: "0.1.0"), runner: Recorder(), effectiveUserID: 0).run())
            XCTAssertFalse(FileManager.default.fileExists(atPath: BundleLayout.current(home: fixture.home).path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent(".local/bin").path))
        }
    }

    func testStableExecutableMapsVersionedBundlePathsToCurrent() {
        let home = URL(fileURLWithPath: "/nonexistent-home/user")
        let root = BundleLayout.installRoot(home: home)
        XCTAssertEqual(
            BundleLayout.stableExecutable(root.appendingPathComponent("0.1.0/bin/inzone-profile"), home: home).path,
            root.appendingPathComponent("current/bin/inzone-profile").path
        )
        for unchanged in [
            "/usr/bin/inzone-profile",
            root.appendingPathComponent("current/bin/inzone-profile").path,
            root.appendingPathComponent("0.1.0/lib/inzone-profile").path,
            root.appendingPathComponent("0.1.0/bin/extra/inzone-profile").path,
        ] {
            XCTAssertEqual(BundleLayout.stableExecutable(URL(fileURLWithPath: unchanged), home: home).path, unchanged)
        }
    }

    func testLauncherPathQuoting() throws {
        XCTAssertEqual(try BundleInstaller.commandLinePath(URL(fileURLWithPath: "/home/u/bin/x")), "/home/u/bin/x")
        XCTAssertEqual(try BundleInstaller.commandLinePath(URL(fileURLWithPath: "/home/a b/x")), "\"/home/a b/x\"")
        for path in ["/home/$USER/x", "/home/a\"b/x", "/home/a\\b/x", "/home/é/x"] {
            XCTAssertThrowsError(try BundleInstaller.commandLinePath(URL(fileURLWithPath: path)), path)
        }
        XCTAssertThrowsError(try BundleInstaller.desktopEntry("[Desktop Entry]\nName=x\n", executable: URL(fileURLWithPath: "/x")))
    }

    func testCompiledUdevRuleMatchesRepositoryRule() throws {
        let rule = try String(
            contentsOf: repository.appendingPathComponent("configs/udev/70-inzone-h9-ii.rules"), encoding: .utf8
        )
        XCTAssertEqual(UdevRuleInstaller.rule, rule)
    }

    func testUdevRuleDetectionAcceptsEtcAndPackagedLocations() throws {
        try withFixture { fixture in
            let root = fixture.root.appendingPathComponent("system")
            XCTAssertFalse(UdevRuleInstaller.isInstalled(root: root))
            let packaged = root.appendingPathComponent("usr/lib/udev/rules.d/70-inzone-h9-ii.rules")
            try FileManager.default.createDirectory(at: packaged.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("# different\n".utf8).write(to: packaged)
            XCTAssertFalse(UdevRuleInstaller.isInstalled(root: root))
            try Data(UdevRuleInstaller.rule.utf8).write(to: packaged)
            XCTAssertTrue(UdevRuleInstaller.isInstalled(root: root))
        }
    }

    func testUdevRuleInstallRunsFixedScriptThroughPkexec() throws {
        let runner = Recorder()
        try UdevRuleInstaller.install(runner: runner)
        let command = try XCTUnwrap(runner.commands.first)
        let rule = Data(UdevRuleInstaller.rule.utf8)
        XCTAssertEqual(command, [
            "pkexec", "/bin/sh", "-c", UdevRuleInstaller.script, "inzone-udev-rule", Digests.sha256(rule),
        ])
        XCTAssertEqual(runner.inputs.first ?? nil, rule)

        let refused = Recorder()
        refused.failure = { CommandError(arguments: $0, status: 126, output: "") }
        XCTAssertThrowsError(try UdevRuleInstaller.install(runner: refused)) {
            XCTAssertTrue($0.localizedDescription.contains("cancelled or refused"), $0.localizedDescription)
        }
    }

    func testUdevScriptInstallsRuleIntoStagedRoot() throws {
        // Runs the real script with /etc and udevadm redirected, to prove the digest gate and the atomic move.
        try withFixture { fixture in
            let etc = fixture.root.appendingPathComponent("etc")
            let tools = fixture.root.appendingPathComponent("tools")
            try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
            let udevadm = tools.appendingPathComponent("udevadm")
            try Data("#!/bin/sh\necho \"$@\" >> \"\(fixture.root.path)/udevadm.log\"\n".utf8).write(to: udevadm)
            XCTAssertEqual(chmod(udevadm.path, 0o755), 0)
            let script = UdevRuleInstaller.script.replacingOccurrences(of: "/etc/udev/rules.d", with: etc.path)
            let rule = Data(UdevRuleInstaller.rule.utf8)
            func run(_ digest: String) throws -> Int32 {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/bin/sh")
                process.arguments = ["-c", script, "inzone-udev-rule", digest]
                process.environment = ["PATH": "\(tools.path):/usr/bin:/bin"]
                let input = Pipe()
                process.standardInput = input
                try process.run()
                try input.fileHandleForWriting.write(contentsOf: rule)
                try input.fileHandleForWriting.close()
                process.waitUntilExit()
                return process.terminationStatus
            }
            XCTAssertNotEqual(try run(String(repeating: "0", count: 64)), 0)
            XCTAssertFalse(FileManager.default.fileExists(atPath: etc.appendingPathComponent("70-inzone-h9-ii.rules").path))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: etc.path), [])

            XCTAssertEqual(try run(Digests.sha256(rule)), 0)
            XCTAssertEqual(try Data(contentsOf: etc.appendingPathComponent("70-inzone-h9-ii.rules")), rule)
            var status = stat()
            XCTAssertEqual(lstat(etc.appendingPathComponent("70-inzone-h9-ii.rules").path, &status), 0)
            XCTAssertEqual(status.st_mode & 0o777, 0o644)
            XCTAssertEqual(
                try String(contentsOf: fixture.root.appendingPathComponent("udevadm.log"), encoding: .utf8),
                "control --reload-rules\ntrigger --action=change --subsystem-match=hidraw\n"
            )
        }
    }
}
