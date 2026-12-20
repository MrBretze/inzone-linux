import Foundation
import Glibc
import InzoneCore

@_silgen_name("renameat2")
private func bundleRenameAt2(
    _ oldDirectory: Int32, _ oldPath: UnsafePointer<CChar>,
    _ newDirectory: Int32, _ newPath: UnsafePointer<CChar>, _ flags: UInt32
) -> Int32

/// Paths shared by the portable bundle, its installed copy and the units that start it.
public enum BundleLayout {
    public static let manifestPath = "share/inzone-linux/bundle.json"
    static let executables = ["inzone-gui", "inzone-profile", "inzone-service", "inzone-tools"]
    static let launchers = ["inzone-gui", "inzone-profile", "inzone-tools"]
    static let desktopEntry = "share/applications/dev.zeroday0619.desktop"
    static let icon = "share/icons/hicolor/scalable/apps/dev.zeroday0619.svg"

    public static func installRoot(home: URL) -> URL {
        home.appendingPathComponent(".local/lib/inzone-linux", isDirectory: true)
    }

    public static func current(home: URL) -> URL {
        installRoot(home: home).appendingPathComponent("current", isDirectory: true)
    }

    /// Maps an executable inside an installed versioned bundle to its stable `current` path,
    /// so units written by setup keep working after an update removes the old version.
    public static func stableExecutable(_ executable: URL, home: URL) -> URL {
        let root = installRoot(home: home).standardizedFileURL.resolvingSymlinksInPath().pathComponents
        let components = executable.standardizedFileURL.pathComponents
        guard components.count == root.count + 3, Array(components.prefix(root.count)) == root else {
            return executable
        }
        let tail = components.suffix(3)
        let version = tail[tail.startIndex]
        guard version != "current", tail[tail.startIndex + 1] == "bin" else { return executable }
        return current(home: home).appendingPathComponent("bin/\(tail[tail.startIndex + 2])")
    }

    static func isValidVersion(_ version: String) -> Bool {
        let bytes = Array(version.utf8)
        guard (1...64).contains(bytes.count), version != "current" else { return false }
        func allowed(_ byte: UInt8) -> Bool {
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
        }
        return allowed(bytes[0]) && bytes.allSatisfy { allowed($0) || [46, 95, 43, 45].contains($0) }
    }
}

public struct BundleInstallOptions: Sendable {
    public let bundle: URL
    public let home: URL
    public let restartAudio: Bool
    /// False when an AppImage manager such as Gear Lever owns the menu entry: the installer then
    /// writes none and removes the one an earlier installation of the bundle added.
    public let desktopEntry: Bool

    public init(bundle: URL, home: URL, restartAudio: Bool = false, desktopEntry: Bool = true) {
        self.bundle = bundle
        self.home = home
        self.restartAudio = restartAudio
        self.desktopEntry = desktopEntry
    }
}

public struct BundleInstallResult: Equatable, Sendable {
    public let version: String
    public let copied: Bool
    public let changedFiles: [String]
    public let backup: URL?
    public let audioRestartNeeded: Bool
    public let audioRestarted: Bool
}

/// Installs a portable bundle under ~/.local without root: the bundle itself, launchers,
/// desktop entry, D-Bus activation, the control unit and the LADSPA search path for PipeWire.
public struct BundleInstaller {
    public let options: BundleInstallOptions
    private let runner: any CommandRunning
    private let effectiveUserID: uid_t
    private let runtimeHome: URL
    private let activatesSession: Bool
    private let manager = FileManager.default

    public init(options: BundleInstallOptions, runner: any CommandRunning = SystemCommandRunner(), activatesSession: Bool) {
        self.init(
            options: options, runner: runner, effectiveUserID: Glibc.geteuid(),
            runtimeHome: InzonePaths().home, activatesSession: activatesSession
        )
    }

    init(
        options: BundleInstallOptions, runner: any CommandRunning, effectiveUserID: uid_t,
        runtimeHome: URL, activatesSession: Bool
    ) {
        self.options = options
        self.runner = runner
        self.effectiveUserID = effectiveUserID
        self.runtimeHome = runtimeHome
        self.activatesSession = activatesSession
    }

    @discardableResult
    public func run() throws -> BundleInstallResult {
        guard effectiveUserID != 0 else {
            throw InzoneError.message("The bundle installs for the desktop user and must not run as root.")
        }
        let home = try Installer.validatedHome(options.home, runtimeHome: runtimeHome, effectiveUserID: effectiveUserID)
        let bundle = options.bundle.standardizedFileURL.resolvingSymlinksInPath()
        let version = try Self.manifestVersion(bundle: bundle)
        try Self.requireExecutables(in: bundle)

        let installRoot = BundleLayout.installRoot(home: home)
        try manager.createDirectory(at: installRoot, withIntermediateDirectories: true)
        let lock = try FileLock(url: installRoot.appendingPathComponent(".install.lock"))
        defer { withExtendedLifetime(lock) {} }

        let canonicalRoot = installRoot.resolvingSymlinksInPath().path + "/"
        let alreadyInstalled = bundle.path.hasPrefix(canonicalRoot)
        let previousCurrent = try? manager.destinationOfSymbolicLink(
            atPath: BundleLayout.current(home: home).path
        )
        var copied = false
        if !alreadyInstalled {
            try publishVersion(from: bundle, version: version, root: installRoot)
            copied = true
        }
        do {
            try pointCurrent(at: version, root: installRoot)
            let installed = BundleLayout.current(home: home)
            let outcome = try writeIntegration(home: home, installed: installed)
            if copied { removeStaleVersions(root: installRoot, keeping: [version, previousCurrent].compactMap { $0 }) }
            var restarted = false
            if activatesSession {
                _ = try runner.run(["systemctl", "--user", "daemon-reload"], input: nil, timeout: 30)
                // dbus-broker and dbus-daemon only rescan service directories on reload.
                _ = try? runner.run([
                    "busctl", "--user", "call", "org.freedesktop.DBus", "/org/freedesktop/DBus",
                    "org.freedesktop.DBus", "ReloadConfig",
                ], input: nil, timeout: 15)
                if options.restartAudio, outcome.audioChanged {
                    _ = try runner.run([
                        "systemctl", "--user", "restart", "pipewire.service", "wireplumber.service",
                        "pipewire-pulse.service",
                    ], input: nil, timeout: 30)
                    restarted = true
                }
            }
            return BundleInstallResult(
                version: version, copied: copied, changedFiles: outcome.changed, backup: outcome.backup,
                audioRestartNeeded: outcome.audioChanged && !restarted, audioRestarted: restarted
            )
        } catch {
            if copied {
                if let previousCurrent { try? pointCurrent(at: previousCurrent, root: installRoot) }
                else { try? manager.removeItem(at: BundleLayout.current(home: home)) }
            }
            throw error
        }
    }

    static func manifestVersion(bundle: URL) throws -> String {
        let manifest = bundle.appendingPathComponent(BundleLayout.manifestPath)
        guard let object = try? JSONSupport.decode(Data(contentsOf: manifest)) as? [String: Any],
              object["format"] as? Int == 1, object["name"] as? String == "inzone-linux",
              let version = object["version"] as? String else {
            throw InzoneError.message("This directory is not an INZONE bundle: \(BundleLayout.manifestPath) is missing or invalid.")
        }
        guard BundleLayout.isValidVersion(version) else {
            throw InzoneError.message("The bundle manifest has an invalid version.")
        }
        return version
    }

    static func requireExecutables(in bundle: URL) throws {
        for name in BundleLayout.executables {
            var status = stat()
            let path = bundle.appendingPathComponent("bin/\(name)").path
            guard Glibc.lstat(path, &status) == 0, (status.st_mode & S_IFMT) == S_IFREG,
                  status.st_mode & 0o111 != 0 else {
                throw InzoneError.message("The bundle is incomplete: bin/\(name) is missing or not executable.")
            }
        }
    }

    // MARK: Versioned copy

    private func publishVersion(from bundle: URL, version: String, root: URL) throws {
        let stage = root.appendingPathComponent(".stage-\(UUID().uuidString)", isDirectory: true)
        defer { try? manager.removeItem(at: stage) }
        try Self.copyTree(from: bundle, to: stage, bundleRoot: bundle)
        try Self.requireExecutables(in: stage)
        let target = root.appendingPathComponent(version, isDirectory: true)
        var status = stat()
        if Glibc.lstat(target.path, &status) == 0 {
            let result = stage.path.withCString { source in
                target.path.withCString { destination in
                    bundleRenameAt2(AT_FDCWD, source, AT_FDCWD, destination, 2)
                }
            }
            guard result == 0 else {
                throw InzoneError.message("Cannot replace the installed bundle \(version): \(String(cString: strerror(errno))).")
            }
            // The previous copy now sits at the stage path and is removed by the deferred cleanup.
        } else {
            guard Glibc.rename(stage.path, target.path) == 0 else {
                throw InzoneError.message("Cannot publish the installed bundle: \(String(cString: strerror(errno))).")
            }
        }
    }

    /// Copies regular files, directories and relative symbolic links that stay inside the bundle.
    static func copyTree(from source: URL, to destination: URL, bundleRoot: URL) throws {
        guard Glibc.mkdir(destination.path, 0o755) == 0 else {
            throw InzoneError.message("Cannot create \(destination.path): \(String(cString: strerror(errno))).")
        }
        let entries = try FileManager.default.contentsOfDirectory(atPath: source.path).sorted()
        for name in entries {
            let from = source.appendingPathComponent(name)
            let to = destination.appendingPathComponent(name)
            var status = stat()
            guard Glibc.lstat(from.path, &status) == 0 else {
                throw InzoneError.message("Cannot inspect \(from.path): \(String(cString: strerror(errno))).")
            }
            switch status.st_mode & S_IFMT {
            case S_IFDIR:
                try copyTree(from: from, to: to, bundleRoot: bundleRoot)
            case S_IFREG:
                let data = try Data(contentsOf: from)
                let permissions = status.st_mode & 0o111 != 0 ? 0o755 : 0o644
                try AtomicFile.write(data, to: to, permissions: permissions, replacing: false)
            case S_IFLNK:
                let target = try FileManager.default.destinationOfSymbolicLink(atPath: from.path)
                guard symbolicLinkStaysInside(target, linkDirectory: source, root: bundleRoot) else {
                    throw InzoneError.message("The bundle contains a link that leaves the bundle: \(from.path).")
                }
                guard Glibc.symlink(target, to.path) == 0 else {
                    throw InzoneError.message("Cannot create link \(to.path): \(String(cString: strerror(errno))).")
                }
            default:
                throw InzoneError.message("The bundle contains an unsupported file type: \(from.path).")
            }
        }
    }

    static func symbolicLinkStaysInside(_ target: String, linkDirectory: URL, root: URL) -> Bool {
        guard !target.isEmpty, !target.hasPrefix("/"), !target.contains("\0") else { return false }
        let rootComponents = root.standardizedFileURL.pathComponents
        var components = linkDirectory.standardizedFileURL.pathComponents
        guard Array(components.prefix(rootComponents.count)) == rootComponents else { return false }
        for part in target.split(separator: "/", omittingEmptySubsequences: true) {
            switch part {
            case ".": continue
            case "..":
                guard components.count > rootComponents.count else { return false }
                components.removeLast()
            default: components.append(String(part))
            }
        }
        return components.count > rootComponents.count
    }

    private func pointCurrent(at version: String, root: URL) throws {
        let current = root.appendingPathComponent("current")
        let temporary = root.appendingPathComponent(".current-\(UUID().uuidString)")
        guard Glibc.symlink(version, temporary.path) == 0 else {
            throw InzoneError.message("Cannot prepare the current bundle link: \(String(cString: strerror(errno))).")
        }
        guard Glibc.rename(temporary.path, current.path) == 0 else {
            let reason = String(cString: strerror(errno))
            _ = Glibc.unlink(temporary.path)
            throw InzoneError.message("Cannot switch the current bundle: \(reason).")
        }
    }

    private func removeStaleVersions(root: URL, keeping: [String]) {
        guard let entries = try? manager.contentsOfDirectory(atPath: root.path) else { return }
        for name in entries where !name.hasPrefix(".") && name != "current" && !keeping.contains(name) {
            try? manager.removeItem(at: root.appendingPathComponent(name))
        }
    }

    // MARK: Desktop integration

    private enum Content: Equatable {
        case file(Data, permissions: Int)
        case link(String)
    }

    private struct IntegrationOutcome {
        let changed: [String]
        let backup: URL?
        let audioChanged: Bool
    }

    static let ladspaDropIns = [
        ".config/systemd/user/pipewire.service.d/50-inzone-ladspa.conf",
        ".config/systemd/user/wireplumber.service.d/50-inzone-ladspa.conf",
    ]

    static func ladspaDropIn() -> String {
        #if arch(arm64)
        let multiarch = "/usr/lib/aarch64-linux-gnu/ladspa"
        #else
        let multiarch = "/usr/lib/x86_64-linux-gnu/ladspa"
        #endif
        let search = ["%h/.local/lib/ladspa", "/usr/local/lib/ladspa", "/usr/lib64/ladspa", "/usr/lib/ladspa", multiarch]
        return """
        # Managed by inzone-tools install-bundle.
        # Hardware-node filter graphs name the INZONE DSP plugin; this lets PipeWire find the
        # copy in the user's home on systems where /usr is read-only.
        [Service]
        Environment=LADSPA_PATH=\(search.joined(separator: ":"))

        """
    }

    private func writeIntegration(home: URL, installed: URL) throws -> IntegrationOutcome {
        let bin = installed.appendingPathComponent("bin")
        // nil content removes the file.
        var files: [(String, Content?)] = BundleLayout.launchers.map {
            (".local/bin/\($0)", .link(bin.appendingPathComponent($0).path))
        }
        let service = bin.appendingPathComponent("inzone-service")
        files.append((".local/share/dbus-1/services/dev.zeroday0619.service", .file(Data("""
        [D-BUS Service]
        Name=dev.zeroday0619
        Exec=\(try Self.commandLinePath(service))
        SystemdService=inzone-control.service

        """.utf8), permissions: 0o644)))
        files.append((".local/share/systemd/user/inzone-control.service", .file(Data("""
        [Unit]
        Description=INZONE headset control service
        After=pipewire.service pipewire-pulse.service

        [Service]
        Type=dbus
        BusName=dev.zeroday0619
        ExecStart=\(try Installer.systemdExecutable(service))
        Restart=on-failure
        RestartSec=2

        [Install]
        WantedBy=default.target

        """.utf8), permissions: 0o644)))
        let desktopPath = ".local/share/applications/dev.zeroday0619.desktop"
        let iconPath = ".local/share/icons/hicolor/scalable/apps/dev.zeroday0619.svg"
        if options.desktopEntry {
            let desktop = try String(contentsOf: installed.appendingPathComponent(BundleLayout.desktopEntry), encoding: .utf8)
            files.append((desktopPath, .file(
                Data(try Self.desktopEntry(desktop, executable: bin.appendingPathComponent("inzone-gui")).utf8),
                permissions: 0o644
            )))
            files.append((iconPath, .file(
                try Data(contentsOf: installed.appendingPathComponent(BundleLayout.icon)), permissions: 0o644
            )))
        } else if Self.isBundleDesktopEntry(home.appendingPathComponent(desktopPath), home: home) {
            files += [(desktopPath, nil), (iconPath, nil)]
        }
        let dropIn = Data(Self.ladspaDropIn().utf8)
        files += Self.ladspaDropIns.map { ($0, .file(dropIn, permissions: 0o644)) }

        var changed = [String]()
        var restorations = [(URL, Content?)]()
        var backup: URL?
        do {
            for (relative, content) in files {
                let destination = home.appendingPathComponent(relative)
                let existing = try Self.currentContent(at: destination)
                guard existing != content else { continue }
                if let existing {
                    let root = try backup ?? {
                        let created = home.appendingPathComponent(".local/state/inzone-linux/backups/bundle-\(Self.stamp())")
                        backup = created
                        return created
                    }()
                    try Self.place(existing, at: root.appendingPathComponent(relative))
                }
                restorations.append((destination, existing))
                if let content { try Self.place(content, at: destination) }
                else { try manager.removeItem(at: destination) }
                changed.append(relative)
            }
        } catch {
            for (destination, previous) in restorations.reversed() {
                if let previous { try? Self.place(previous, at: destination) }
                else { try? manager.removeItem(at: destination) }
            }
            throw error
        }
        let audioChanged = changed.contains { Self.ladspaDropIns.contains($0) }
        return IntegrationOutcome(changed: changed, backup: backup, audioChanged: audioChanged)
    }

    private static func currentContent(at url: URL) throws -> Content? {
        var status = stat()
        guard Glibc.lstat(url.path, &status) == 0 else {
            guard errno == ENOENT else {
                throw InzoneError.message("Cannot inspect \(url.path): \(String(cString: strerror(errno))).")
            }
            return nil
        }
        switch status.st_mode & S_IFMT {
        case S_IFLNK: return .link(try FileManager.default.destinationOfSymbolicLink(atPath: url.path))
        case S_IFREG: return .file(try Data(contentsOf: url), permissions: Int(status.st_mode & 0o777))
        default: throw InzoneError.message("Refusing to replace \(url.path): it is not a file or link.")
        }
    }

    private static func place(_ content: Content, at destination: URL) throws {
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        switch content {
        case let .file(data, permissions):
            try AtomicFile.write(data, to: destination, permissions: permissions)
        case let .link(target):
            let temporary = destination.deletingLastPathComponent()
                .appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString)")
            guard Glibc.symlink(target, temporary.path) == 0 else {
                throw InzoneError.message("Cannot create link \(destination.path): \(String(cString: strerror(errno))).")
            }
            guard Glibc.rename(temporary.path, destination.path) == 0 else {
                let reason = String(cString: strerror(errno))
                _ = Glibc.unlink(temporary.path)
                throw InzoneError.message("Cannot replace \(destination.path): \(reason).")
            }
        }
    }

    /// True for a regular desktop entry whose Exec starts an installed bundle; entries written by
    /// other installers or by the user are never removed.
    static func isBundleDesktopEntry(_ url: URL, home: URL) -> Bool {
        guard case let .file(data, _)? = try? currentContent(at: url),
              let text = String(data: data, encoding: .utf8) else { return false }
        let root = BundleLayout.installRoot(home: home).path + "/"
        return text.split(separator: "\n").contains {
            $0.hasPrefix("Exec=\(root)") || $0.hasPrefix("Exec=\"\(root)")
        }
    }

    /// Quotes a path for the shell-like Exec keys of desktop entries and D-Bus service files.
    static func commandLinePath(_ url: URL) throws -> String {
        let path = url.path
        let safe = path.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                || [47, 46, 95, 45, 43, 32].contains($0)
        }
        guard path.hasPrefix("/"), safe else {
            throw InzoneError.message("The installation path contains characters that launchers cannot quote: \(path)")
        }
        return path.contains(" ") ? "\"\(path)\"" : path
    }

    static func desktopEntry(_ template: String, executable: URL) throws -> String {
        let exec = "Exec=" + (try commandLinePath(executable))
        var lines = template.components(separatedBy: "\n")
        let indices = lines.indices.filter { lines[$0].hasPrefix("Exec=") }
        guard indices.count == 1, let index = indices.first else {
            throw InzoneError.message("The bundled desktop entry must contain exactly one Exec line.")
        }
        lines[index] = exec
        return lines.joined(separator: "\n")
    }

    private static func stamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd'T'HHmmssSSS"
        return formatter.string(from: Date()) + "-" + UUID().uuidString
    }
}

/// Installs the only root-owned file the bundle needs: the udev rule that gives the active
/// desktop user access to the headset. The rule text is compiled in, so nothing user-writable
/// is read or executed as root.
public enum UdevRuleInstaller {
    public static let rule = """
    # INZONE H9 II control interface, accessible only to the active local desktop user.
    SUBSYSTEM=="hidraw", ATTRS{idVendor}=="054c", ATTRS{idProduct}=="0fa8", TAG+="uaccess"

    """

    static let locations = [
        "etc/udev/rules.d/70-inzone-h9-ii.rules",
        "usr/lib/udev/rules.d/70-inzone-h9-ii.rules",
        "lib/udev/rules.d/70-inzone-h9-ii.rules",
    ]

    /// Fixed script run by pkexec. It receives the rule on standard input and its SHA-256 as $1.
    static let script = """
    set -eu
    umask 022
    directory=/etc/udev/rules.d
    mkdir -p "$directory"
    temporary=$(mktemp "$directory/.70-inzone-h9-ii.XXXXXX")
    trap 'rm -f "$temporary"' EXIT
    head -c 4096 > "$temporary"
    printf '%s  %s\\n' "$1" "$temporary" | sha256sum -c --status
    chmod 0644 "$temporary"
    mv -f "$temporary" "$directory/70-inzone-h9-ii.rules"
    trap - EXIT
    udevadm control --reload-rules
    udevadm trigger --action=change --subsystem-match=hidraw
    """

    public static func isInstalled(root: URL = URL(fileURLWithPath: "/")) -> Bool {
        let expected = Data(rule.utf8)
        return locations.contains { (try? Data(contentsOf: root.appendingPathComponent($0))) == expected }
    }

    public static func install(runner: any CommandRunning = SystemCommandRunner()) throws {
        let data = Data(rule.utf8)
        do {
            _ = try runner.run(
                ["pkexec", "/bin/sh", "-c", script, "inzone-udev-rule", Digests.sha256(data)],
                input: data, timeout: .infinity
            )
        } catch let error as CommandError where error.status == 126 || error.status == 127 {
            throw InzoneError.message("Administrator authorization was cancelled or refused. The udev rule was not installed.")
        }
    }
}
