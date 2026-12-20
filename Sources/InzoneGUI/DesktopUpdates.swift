import Foundation

/// Looks for a newer release through `inzone-tools check-update` and records the user's choices.
@MainActor
final class DesktopUpdates {
    struct Release {
        let version: String
        let url: String
        let notes: String
        let published: String
    }

    /// status is unavailable, disabled, current, skipped, available or error.
    struct Outcome {
        let status: String
        let automatic: Bool?
        let current: String
        let release: Release?
        let detail: String
        let forced: Bool
    }

    /// Drains a pipe on a background queue so release notes larger than the pipe buffer cannot block the child.
    private final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private var data: Data?

        init(_ pipe: Pipe) {
            let handle = pipe.fileHandleForReading
            DispatchQueue.global(qos: .utility).async { [self] in
                let contents = handle.readDataToEndOfFile()
                lock.withLock { data = contents }
            }
        }

        var contents: Data? { lock.withLock { data } }
    }

    private var process: Process?
    private var output: Collector?
    private var errors: Collector?
    private var forced = false

    /// The check reads release.json next to the running executable, never an older installed copy.
    static func tools(executableDirectory: URL) -> URL {
        executableDirectory.appendingPathComponent("inzone-tools")
    }

    var isRunning: Bool { process != nil }

    func start(tools: URL, force: Bool) throws {
        guard process == nil else { return }
        try launch(tools: tools, arguments: ["check-update"] + (force ? ["--force"] : []))
        forced = force
    }

    func result() -> Outcome? {
        guard let process, !process.isRunning, let data = output?.contents, let errorData = errors?.contents else { return nil }
        defer { self.process = nil; self.output = nil; self.errors = nil }
        let message = String(decoding: errorData, as: UTF8.self)
            .split(separator: "\n").filter { !$0.contains("no version information available") }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationReason == .exit, process.terminationStatus == 0,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let status = object["status"] as? String else {
            return Outcome(
                status: "error", automatic: nil, current: "", release: nil,
                detail: message.isEmpty ? "The update check did not complete." : message, forced: forced
            )
        }
        var release: Release?
        if let info = object["release"] as? [String: Any], let version = info["version"] as? String,
           let url = info["url"] as? String {
            release = Release(
                version: version, url: url, notes: info["notes"] as? String ?? "",
                published: info["published"] as? String ?? ""
            )
        }
        return Outcome(
            status: status, automatic: object["automatic"] as? Bool, current: object["current"] as? String ?? "",
            release: release, detail: "", forced: forced
        )
    }

    /// Saves a preference without waiting; a failure only means the choice is asked again later.
    static func save(tools: URL, arguments: [String]) {
        let task = Process()
        task.executableURL = tools
        task.arguments = ["check-update"] + arguments
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try? task.run()
    }

    private func launch(tools: URL, arguments: [String]) throws {
        let task = Process()
        let pipe = Pipe()
        let errorPipe = Pipe()
        task.executableURL = tools
        task.arguments = arguments
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = pipe
        task.standardError = errorPipe
        try task.run()
        output = Collector(pipe)
        errors = Collector(errorPipe)
        process = task
    }
}
