import Foundation

/// Detects a portable bundle and installs it for the desktop user through `inzone-tools install-bundle`.
@MainActor
final class DesktopBundle {
    /// Where the running executable lives and what is already installed under ~/.local.
    struct Context {
        let executableDirectory: URL
        let bundleVersion: String?
        let installedVersion: String?
        let installRoot: URL
        let runningFromInstalledCopy: Bool

        /// none: package or source install; installed: nothing to do; available/update: offer installation.
        var stage: String {
            guard let bundleVersion else { return "none" }
            if runningFromInstalledCopy || installedVersion == bundleVersion { return "installed" }
            return installedVersion == nil ? "available" : "update"
        }

        var isBundle: Bool { bundleVersion != nil }

        /// Tools that write units must come from the installed copy, never from a temporary bundle mount.
        var toolsExecutable: URL {
            let installed = installRoot.appendingPathComponent("current/bin/inzone-tools")
            if isBundle, !runningFromInstalledCopy, FileManager.default.isExecutableFile(atPath: installed.path) {
                return installed
            }
            return executableDirectory.appendingPathComponent("inzone-tools")
        }
    }

    static let manifestPath = "share/inzone-linux/bundle.json"

    static func context(
        executable: URL = URL(fileURLWithPath: "/proc/self/exe"),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Context {
        let directory = executable.resolvingSymlinksInPath().deletingLastPathComponent()
        let bundleRoot = directory.deletingLastPathComponent()
        let home = URL(fileURLWithPath: environment["HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.path)
            .standardizedFileURL.resolvingSymlinksInPath()
        let installRoot = home.appendingPathComponent(".local/lib/inzone-linux", isDirectory: true)
        let canonicalRoot = installRoot.resolvingSymlinksInPath().path + "/"
        return Context(
            executableDirectory: directory,
            bundleVersion: version(at: bundleRoot),
            installedVersion: version(at: installRoot.appendingPathComponent("current")),
            installRoot: installRoot,
            runningFromInstalledCopy: bundleRoot.path.hasPrefix(canonicalRoot)
        )
    }

    private static func version(at root: URL) -> String? {
        guard let data = try? Data(contentsOf: root.appendingPathComponent(manifestPath)),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["format"] as? Int == 1, object["name"] as? String == "inzone-linux",
              let version = object["version"] as? String, !version.isEmpty else { return nil }
        return version
    }

    private var process: Process?
    private var output: Pipe?

    func start(context: Context) throws {
        guard process == nil else { throw CocoaError(.userCancelled) }
        let task = Process()
        let pipe = Pipe()
        task.executableURL = context.executableDirectory.appendingPathComponent("inzone-tools")
        task.arguments = ["install-bundle", "--restart-audio"]
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = pipe
        task.standardError = pipe
        try task.run()
        output = pipe
        process = task
    }

    func result() -> (stage: String, detail: String)? {
        guard let process, !process.isRunning, let output else { return nil }
        defer { self.process = nil; self.output = nil }
        let message = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .split(separator: "\n").filter { !$0.contains("no version information available") }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if process.terminationReason == .exit, process.terminationStatus == 0 {
            return ("done", "INZONE is installed for your user and now opens from the applications menu.")
        }
        return ("error", message.isEmpty ? "The installation stopped before it completed." : message)
    }

    /// Starts the installed application; the caller quits this instance when it returns true.
    static func launchInstalled(context: Context, openSetup: Bool) -> Bool {
        let task = Process()
        task.executableURL = context.installRoot.appendingPathComponent("current/bin/inzone-gui")
        task.arguments = openSetup ? ["--open-setup"] : []
        // Library and QML paths may point into an AppImage mount that disappears when this instance quits.
        var environment = ProcessInfo.processInfo.environment
        for name in [
            "LD_LIBRARY_PATH", "QT_PLUGIN_PATH", "QML_IMPORT_PATH", "QML2_IMPORT_PATH",
            "QT_QPA_PLATFORM_PLUGIN_PATH", "APPDIR", "APPIMAGE", "ARGV0", "OWD",
        ] { environment.removeValue(forKey: name) }
        task.environment = environment
        task.standardInput = FileHandle.nullDevice
        do { try task.run() } catch { return false }
        return true
    }
}
