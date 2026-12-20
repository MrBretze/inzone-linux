import Foundation

@MainActor
final class DesktopSystemRepair {
    private enum Helper {
        /// The Debian package's helper checks and repairs the system plugin and udev rule.
        case packaged
        /// A portable bundle only needs the udev rule, installed through inzone-tools and pkexec.
        case bundle
    }

    private var process: Process?
    private var output: Pipe?
    private var requested = false
    private var helper = Helper.packaged

    func start(request: Bool) throws -> Bool {
        guard process == nil else { return false }
        let task = Process()
        let context = DesktopBundle.context()
        if context.isBundle {
            helper = .bundle
            task.executableURL = context.toolsExecutable
            task.arguments = ["install-udev-rule"] + (request ? [] : ["--check"])
        } else {
            helper = .packaged
            let prefix = context.executableDirectory.deletingLastPathComponent()
            let repair = prefix.appendingPathComponent("libexec/inzone-linux/repair-system")
            // Source installations do not own the Debian package's system components.
            if !FileManager.default.fileExists(atPath: repair.path), prefix.path != "/usr" { return false }
            task.executableURL = repair
            task.arguments = [request ? "--request" : "--check"]
        }
        let pipe = Pipe()
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = pipe
        task.standardError = pipe
        try task.run()
        requested = request
        output = pipe
        process = task
        return true
    }

    func result() -> (stage: String, detail: String)? {
        guard let process, !process.isRunning, let output else { return nil }
        defer { self.process = nil; self.output = nil }
        let message = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .split(separator: "\n").filter { !$0.contains("no version information available") }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if process.terminationReason == .exit {
            switch (helper, requested, process.terminationStatus) {
            case (.packaged, false, 0): return ("idle", "")
            case (.packaged, false, 10): return ("required", message)
            case (.bundle, false, 0):
                return message == "installed" ? ("idle", "")
                    : ("required", "The headset needs a USB access rule. Installing it asks for your administrator password once.")
            case (_, true, 0): return ("done", "System files are ready. Reconnect the headset if USB access was repaired.")
            case (.packaged, true, 126): return ("required", "Authentication was cancelled. You can retry the repair.")
            case (.packaged, true, 127): return ("required", "Administrator authentication was denied or unavailable. Check that your desktop authentication agent is running and retry.")
            default: break
            }
        }
        return (requested ? "required" : "error", message.isEmpty ? "Could not check or repair the INZONE system files." : message)
    }
}
