import Foundation
import Glibc

@_silgen_name("renameat2")
private func atomicFileRenameAt2(
    _ oldDirectory: Int32, _ oldPath: UnsafePointer<CChar>,
    _ newDirectory: Int32, _ newPath: UnsafePointer<CChar>, _ flags: UInt32
) -> Int32

public enum InzoneError: Error, LocalizedError, Sendable {
    case message(String)

    public var errorDescription: String? {
        switch self {
        case .message(let message): message
        }
    }
}

public struct InzonePaths: Sendable {
    public let home: URL
    public var configDirectory: URL { home.appendingPathComponent(".config/inzone-h9-ii") }
    public var activeProfile: URL {
        home.appendingPathComponent(".config/wireplumber/wireplumber.conf.d/51-inzone-h9-ii.conf")
    }
    public var activeDSPProfile: URL {
        configDirectory.appendingPathComponent("filter-chain.conf.d/51-inzone-h9-ii-dsp.conf")
    }
    public var filterChainConfiguration: URL {
        configDirectory.appendingPathComponent("filter-chain.conf")
    }
    public var legacyDSPProfile: URL {
        home.appendingPathComponent(".config/pipewire/pipewire.conf.d/51-inzone-h9-ii-dsp.conf")
    }
    public var shareDirectory: URL { home.appendingPathComponent(".local/share/inzone-linux") }
    public var assetsDirectory: URL { shareDirectory.appendingPathComponent("assets") }
    public var pluginURL: URL { home.appendingPathComponent(".local/lib/ladspa/inzone_dsp.so") }
    public var debugLog: URL { home.appendingPathComponent(".local/state/inzone-linux/debug.log") }

    public init(home: URL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOME"]
        ?? FileManager.default.homeDirectoryForCurrentUser.path)) {
        // Atomic Fedora variants expose /home as a root-owned link to /var/home; the
        // symlink-refusing directory walks below the home need its canonical path.
        self.home = home.standardizedFileURL.resolvingSymlinksInPath()
    }
}

public protocol DiagnosticLogging: Sendable {
    func log(_ message: String)
}

public struct DisabledDiagnosticLogger: DiagnosticLogging {
    public init() {}
    public func log(_ message: String) {}
}

public final class DiagnosticLogger: DiagnosticLogging, @unchecked Sendable {
    private let lock = NSLock()
    private let fileHandle: FileHandle
    private let echoToStandardError: Bool

    public init(file: URL, echoToStandardError: Bool = false) throws {
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let descriptor = Glibc.open(
            file.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600)
        )
        guard descriptor >= 0 else {
            throw InzoneError.message("Cannot open debug log at \(file.path): \(String(cString: strerror(errno))).")
        }
        var status = stat()
        guard Glibc.fstat(descriptor, &status) == 0, (status.st_mode & S_IFMT) == S_IFREG,
              status.st_uid == Glibc.geteuid(), Glibc.fchmod(descriptor, mode_t(0o600)) == 0 else {
            Glibc.close(descriptor)
            throw InzoneError.message("The debug log must be a regular file owned by the current user.")
        }
        fileHandle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        self.echoToStandardError = echoToStandardError
    }

    deinit { try? fileHandle.close() }

    public func log(_ message: String) {
        let safeMessage = TerminalOutput.escaped(message, preservingNewlines: false)
        let line = "[\(Date().ISO8601Format())] \(safeMessage)\n"
        let data = Data(line.utf8)
        lock.lock()
        defer { lock.unlock() }
        try? fileHandle.write(contentsOf: data)
        if echoToStandardError { try? FileHandle.standardError.write(contentsOf: data) }
    }
}

public enum JSONSupport {
    public static func decode(_ data: Data) throws -> Any {
        try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    public static func encode(_ value: Any, pretty: Bool = true) throws -> String {
        var options: JSONSerialization.WritingOptions = [.sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes]
        if pretty { options.insert(.prettyPrinted) }
        let data = try JSONSerialization.data(withJSONObject: value, options: options)
        guard let text = String(data: data, encoding: .utf8) else {
            throw InzoneError.message("JSON output is not UTF-8.")
        }
        return text
    }
}

public enum TerminalOutput {
    public static func escaped(_ text: String, preservingNewlines: Bool = false) -> String {
        var result = ""
        result.reserveCapacity(text.utf8.count)
        for scalar in text.unicodeScalars {
            let value = scalar.value
            if preservingNewlines, value == 0x0A {
                result.unicodeScalars.append(scalar)
                continue
            }
            let category = scalar.properties.generalCategory
            let unsafe = value < 0x20 || value == 0x7F || (0x80...0x9F).contains(value)
                || category == .control || category == .format || category == .lineSeparator
                || category == .paragraphSeparator || category == .surrogate
            if unsafe {
                let digits = String(value, radix: 16, uppercase: true)
                result += "\\u{" + String(repeating: "0", count: max(0, 4 - digits.count)) + digits + "}"
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }
}

public enum AtomicFile {
    public final class StagedFile {
        public let fileHandle: FileHandle
        let temporaryURL: URL

        private let directoryDescriptor: Int32
        private let closesDirectoryDescriptor: Bool
        private let destinationName: String
        private let temporaryName: String
        private let permissions: Int
        private let replacing: Bool
        private var published = false

        fileprivate init(
            directoryDescriptor: Int32, closesDirectoryDescriptor: Bool,
            destinationName: String, directoryURL: URL?, permissions: Int, replacing: Bool
        ) throws {
            try AtomicFile.validate(name: destinationName, permissions: permissions)
            let stagedName = ".\(destinationName).\(UUID().uuidString)"
            let descriptor = Glibc.openat(
                directoryDescriptor, stagedName,
                O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600)
            )
            guard descriptor >= 0 else {
                let error = AtomicFile.posixError("Create temporary file", path: destinationName)
                if closesDirectoryDescriptor { Glibc.close(directoryDescriptor) }
                throw error
            }

            self.destinationName = destinationName
            self.permissions = permissions
            self.replacing = replacing
            self.directoryDescriptor = directoryDescriptor
            self.closesDirectoryDescriptor = closesDirectoryDescriptor
            temporaryName = stagedName
            temporaryURL = (directoryURL ?? URL(fileURLWithPath: ".")).appendingPathComponent(stagedName)
            fileHandle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        }

        deinit {
            _ = Glibc.unlinkat(directoryDescriptor, temporaryName, 0)
            if closesDirectoryDescriptor { Glibc.close(directoryDescriptor) }
        }

        public func publish() throws {
            guard !published else {
                throw InzoneError.message("Temporary file was already published as \(destinationName).")
            }
            let descriptor = fileHandle.fileDescriptor
            guard Glibc.fchmod(descriptor, mode_t(permissions)) == 0 else {
                throw AtomicFile.posixError("Set temporary file permissions", path: destinationName)
            }
            guard Glibc.fsync(descriptor) == 0 else {
                throw AtomicFile.posixError("Synchronize temporary file", path: destinationName)
            }
            var descriptorStatus = stat()
            guard Glibc.fstat(descriptor, &descriptorStatus) == 0 else {
                throw AtomicFile.posixError("Inspect temporary file", path: destinationName)
            }
            let renameResult: Int32
            if replacing {
                renameResult = Glibc.renameat(
                    directoryDescriptor, temporaryName, directoryDescriptor, destinationName
                )
            } else {
                renameResult = temporaryName.withCString { temporaryPath in
                    destinationName.withCString { destinationPath in
                        atomicFileRenameAt2(
                            directoryDescriptor, temporaryPath,
                            directoryDescriptor, destinationPath, 1
                        )
                    }
                }
            }
            guard renameResult == 0 else {
                throw AtomicFile.posixError("Replace destination file", path: destinationName)
            }
            var destinationStatus = stat()
            guard Glibc.fstatat(
                directoryDescriptor, destinationName, &destinationStatus, AT_SYMLINK_NOFOLLOW
            ) == 0,
                  (destinationStatus.st_mode & S_IFMT) == S_IFREG,
                  destinationStatus.st_dev == descriptorStatus.st_dev,
                  destinationStatus.st_ino == descriptorStatus.st_ino else {
                _ = Glibc.unlinkat(directoryDescriptor, destinationName, 0)
                throw InzoneError.message("Published file identity changed for \(destinationName).")
            }
            published = true
            // The rename is already committed, so directory synchronization cannot be reported as a pre-commit failure.
            _ = AtomicFile.synchronizeDirectoryAfterCommit(directoryDescriptor)
        }

        public func publishAndTakeFileHandle() throws -> FileHandle {
            try publish()
            return fileHandle
        }
    }

    public static func stage(
        for destination: URL, permissions: Int = 0o600, replacing: Bool = true
    ) throws -> StagedFile {
        try validate(name: destination.lastPathComponent, permissions: permissions)
        let directory = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let directoryDescriptor = Glibc.open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard directoryDescriptor >= 0 else {
            throw posixError("Open destination directory", path: directory.path)
        }
        return try StagedFile(
            directoryDescriptor: directoryDescriptor, closesDirectoryDescriptor: true,
            destinationName: destination.lastPathComponent, directoryURL: directory,
            permissions: permissions, replacing: replacing
        )
    }

    public static func write(
        _ data: Data, to destination: URL,
        permissions: Int = 0o600, replacing: Bool = true
    ) throws {
        let stagedFile = try stage(for: destination, permissions: permissions, replacing: replacing)
        try stagedFile.fileHandle.write(contentsOf: data)
        try stagedFile.publish()
    }

    public static func write(
        _ data: Data, inDirectoryDescriptor directoryDescriptor: Int32,
        name: String, permissions: Int = 0o600, replacing: Bool = true
    ) throws {
        let stagedFile = try StagedFile(
            directoryDescriptor: directoryDescriptor, closesDirectoryDescriptor: false,
            destinationName: name, directoryURL: nil,
            permissions: permissions, replacing: replacing
        )
        try stagedFile.fileHandle.write(contentsOf: data)
        try stagedFile.publish()
    }

    @discardableResult
    static func synchronizeDirectoryAfterCommit(
        _ descriptor: Int32, synchronizer: (Int32) -> Int32 = { Glibc.fsync($0) }
    ) -> Bool {
        while synchronizer(descriptor) != 0 {
            guard errno == EINTR else { return false }
        }
        return true
    }

    private static func posixError(_ operation: String, path: String) -> InzoneError {
        .message("\(operation) for \(path): \(String(cString: strerror(errno))).")
    }

    private static func validate(name: String, permissions: Int) throws {
        guard (0...0o7777).contains(permissions) else {
            throw InzoneError.message("Invalid file permissions for \(name).")
        }
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0") else {
            throw InzoneError.message("Invalid destination filename: \(name).")
        }
    }
}

public final class FileLock {
    private let descriptor: Int32

    public init(url: URL, nonblocking: Bool = true) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        descriptor = Glibc.open(url.path, O_WRONLY | O_CREAT | O_CLOEXEC, mode_t(0o600))
        guard descriptor >= 0 else {
            throw InzoneError.message("Cannot open lock \(url.path): \(String(cString: strerror(errno))).")
        }
        guard flock(descriptor, LOCK_EX | (nonblocking ? LOCK_NB : 0)) == 0 else {
            let reason = String(cString: strerror(errno))
            Glibc.close(descriptor)
            throw InzoneError.message("Another operation holds \(url.lastPathComponent): \(reason).")
        }
    }

    deinit {
        _ = flock(descriptor, LOCK_UN)
        Glibc.close(descriptor)
    }
}

public struct CommandError: Error, LocalizedError, Sendable {
    public let arguments: [String]
    public let status: Int32
    public let output: String
    public let timedOut: Bool

    public init(arguments: [String], status: Int32, output: String, timedOut: Bool = false) {
        self.arguments = arguments
        self.status = status
        self.output = output
        self.timedOut = timedOut
    }

    public var errorDescription: String? {
        let reason = timedOut ? "timed out" : "exited with status \(status)"
        let detail = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(arguments.first ?? "Command") \(reason)." + (detail.isEmpty ? "" : " \(detail)")
    }
}

public protocol CommandRunning: Sendable {
    func run(_ arguments: [String], input: Data?, timeout: TimeInterval) throws -> String
}

extension CommandRunning {
    public func run(_ arguments: [String], input: Data? = nil, timeout: TimeInterval = 15) throws -> String {
        try run(arguments, input: input, timeout: timeout)
    }
}

/// Command-line tools that a portable bundle ships for systems that lack them, such as `pactl`, which
/// Ubuntu does not install by default. The directory is appended to PATH, so system tools still win.
public enum BundledTools {
    public static let relativeDirectory = "../lib/inzone-linux/tools"

    public static let directory: String? = locate(
        executable: (try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe")) ?? "")

    static func locate(executable: String) -> String? {
        guard executable.hasPrefix("/") else { return nil }
        let candidate = URL(fileURLWithPath: executable).deletingLastPathComponent()
            .appendingPathComponent(relativeDirectory).standardizedFileURL.path
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: candidate, isDirectory: &isDirectory),
              isDirectory.boolValue else { return nil }
        return candidate
    }

    /// Returns the environment with the bundled tools appended to PATH, or nil when nothing changes.
    public static func environment(_ base: [String: String], directory: String? = directory) -> [String: String]? {
        guard let directory else { return nil }
        let path = base["PATH"].flatMap { $0.isEmpty ? nil : $0 } ?? "/usr/local/bin:/usr/bin:/bin"
        guard !path.split(separator: ":").contains(Substring(directory)) else { return nil }
        var result = base
        result["PATH"] = path + ":" + directory
        return result
    }
}

public struct SystemCommandRunner: CommandRunning {
    private let logger: any DiagnosticLogging

    public init(logger: any DiagnosticLogging = DisabledDiagnosticLogger()) {
        self.logger = logger
    }

    public func run(_ arguments: [String], input: Data? = nil, timeout: TimeInterval = 15) throws -> String {
        guard let command = arguments.first, !command.isEmpty, timeout > 0 else {
            throw InzoneError.message("A command and positive timeout are required.")
        }
        let startedAt = ProcessInfo.processInfo.systemUptime
        logger.log("command start: \(arguments.joined(separator: " ")); input_bytes=\(input?.count ?? 0); timeout=\(timeout)")
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("inzone-command-\(UUID().uuidString)")
        try manager.createDirectory(at: directory, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: directory) }
        let outputURL = directory.appendingPathComponent("output")
        let errorURL = directory.appendingPathComponent("error")
        let inputURL = directory.appendingPathComponent("input")
        try (input ?? Data()).write(to: inputURL)
        guard manager.createFile(atPath: outputURL.path, contents: nil),
              manager.createFile(atPath: errorURL.path, contents: nil) else {
            throw InzoneError.message("Cannot prepare command output.")
        }
        let outputFile = try FileHandle(forWritingTo: outputURL)
        let errorFile = try FileHandle(forWritingTo: errorURL)
        let inputFile = try FileHandle(forReadingFrom: inputURL)
        defer { try? outputFile.close(); try? errorFile.close(); try? inputFile.close() }
        let process = Process()
        if command.contains("/") {
            process.executableURL = URL(fileURLWithPath: command)
            process.arguments = Array(arguments.dropFirst())
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = arguments
        }
        if let environment = BundledTools.environment(ProcessInfo.processInfo.environment) {
            process.environment = environment
        }
        process.standardInput = inputFile
        process.standardOutput = outputFile
        // Successful JSON commands may emit diagnostics that are not part of their response.
        process.standardError = errorFile
        try process.run()
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        let timedOut = process.isRunning
        if timedOut {
            process.terminate()
            let terminationDeadline = ProcessInfo.processInfo.systemUptime + 0.5
            while process.isRunning && ProcessInfo.processInfo.systemUptime < terminationDeadline {
                Thread.sleep(forTimeInterval: 0.01)
            }
            if process.isRunning { _ = Glibc.kill(process.processIdentifier, SIGKILL) }
        }
        process.waitUntilExit()
        let output = String(decoding: try Data(contentsOf: outputURL), as: UTF8.self)
        let diagnostics = String(decoding: try Data(contentsOf: errorURL), as: UTF8.self)
        guard !timedOut && process.terminationStatus == 0 else {
            logger.log(
                "command failed: \(arguments.joined(separator: " ")); status=\(process.terminationStatus); "
                    + "timed_out=\(timedOut); duration=\(Self.duration(since: startedAt)); "
                    + "output=\(Self.preview(output + diagnostics))"
            )
            throw CommandError(arguments: arguments, status: process.terminationStatus,
                               output: output + diagnostics, timedOut: timedOut)
        }
        logger.log(
            "command finished: \(arguments.joined(separator: " ")); status=0; "
                + "duration=\(Self.duration(since: startedAt)); output=\(Self.preview(output)); "
                + "diagnostics=\(Self.preview(diagnostics))"
        )
        return output
    }

    private static func duration(since start: TimeInterval) -> String {
        String(format: "%.3fs", ProcessInfo.processInfo.systemUptime - start)
    }

    private static func preview(_ output: String) -> String {
        let limit = 4_096
        guard output.utf8.count > limit else { return output }
        let prefix = String(decoding: output.utf8.prefix(limit), as: UTF8.self)
        return prefix + "... [truncated, total_bytes=\(output.utf8.count)]"
    }
}
