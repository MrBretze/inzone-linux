import CInzoneDBus
import Dispatch
import Foundation
import QtBridge

private struct DesktopRequest: Sendable {
    let method: String
    let first: String
    let second: String
    let value: Int32
}

private struct DesktopReply: Sendable {
    let method: String
    let state: String?
    let error: String?
}

private final class DesktopWorker: @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.zeroday0619.desktop.requests")
    private let lock = NSLock()
    private var replies: [DesktopReply] = []

    func submit(_ request: DesktopRequest) {
        queue.async { [self] in
            var response: UnsafeMutablePointer<CChar>?
            var errorMessage: UnsafeMutablePointer<CChar>?
            let status = inzone_dbus_call(
                request.method, request.first, request.second, request.value,
                &response, &errorMessage
            )
            defer {
                if let response { inzone_dbus_free(response) }
                if let errorMessage { inzone_dbus_free(errorMessage) }
            }
            let result: DesktopReply
            if status >= 0, let response {
                result = DesktopReply(method: request.method, state: String(cString: response), error: nil)
            } else {
                result = DesktopReply(
                    method: request.method, state: nil,
                    error: errorMessage.map { String(cString: $0) } ?? "The INZONE service did not return a response."
                )
            }
            lock.lock()
            replies.append(result)
            lock.unlock()
        }
    }

    func takeReply() -> DesktopReply? {
        lock.lock()
        defer { lock.unlock() }
        return replies.isEmpty ? nil : replies.removeFirst()
    }
}

@MainActor
@QtBridgeable
public final class GuiModel {
    public var stateJSON: String = "{}"
    public var busy: Bool = false
    public var refreshing: Bool = false
    public var connected: Bool = false
    public var errorMessage: String = ""
    public var notice: String = ""

    public var setupStage: String = "idle"
    public var setupDetail: String = ""
    public var systemRepairStage: String = "idle"
    public var systemRepairDetail: String = ""
    /// none, installed, available, update, running, done or error; see DesktopBundle.Context.stage.
    public var bundleStage: String = "none"
    public var bundleDetail: String = ""
    public var bundleVersion: String = ""
    /// Gear Lever or another AppImage manager starts this AppImage and owns its menu entry and updates.
    public var bundleManaged: Bool = false
    public var openSetupOnStart: Bool = false
    /// idle, checking, available, current, skipped, disabled, unavailable or error.
    public var updateStage: String = "idle"
    public var updateVersion: String = ""
    public var updateNotes: String = ""
    public var updateURL: String = ""
    public var updatePublished: String = ""
    public var updateDetail: String = ""
    public var updateAutomatic: Bool = true
    /// managed (an AppImage manager such as Gear Lever), bundle (AppImage or tarball) or package (.deb, .rpm).
    public var updateKind: String = "package"
    private let setup = DesktopSetup()
    private let bundle = DesktopBundle()
    private var bundleContext = DesktopBundle.context()
    private var bundleWasFresh = false
    private var bundleAutomatic = false
    private let updates = DesktopUpdates()
    private let systemRepair = DesktopSystemRepair()
    private let worker = DesktopWorker()
    private var connectionError = false

    public init() {
        bundleStage = bundleContext.stage
        bundleVersion = bundleContext.bundleVersion ?? ""
        bundleManaged = bundleContext.managedAppImage
        openSetupOnStart = CommandLine.arguments.contains("--open-setup")
        updateKind = bundleContext.managedAppImage ? "managed" : bundleContext.isBundle ? "bundle" : "package"
        if bundleContext.updatesAutomatically {
            bundleAutomatic = true
            installBundle()
        }
        let arguments = CommandLine.arguments
        let environment = ProcessInfo.processInfo.environment
        // Tests and smoke runs never reach the network.
        if !arguments.contains("--smoke-test"), !arguments.contains("--screenshot"),
           (environment["INZONE_NO_UPDATE_CHECK"] ?? "").isEmpty {
            startUpdateCheck(force: false)
        }
    }

    private var updateTools: URL { DesktopUpdates.tools(executableDirectory: bundleContext.executableDirectory) }

    private func startUpdateCheck(force: Bool) {
        guard !updates.isRunning else { return }
        // Only builds configured with INZONE_RELEASE_REPOSITORY ship release.json; others never check.
        let channel = bundleContext.executableDirectory.deletingLastPathComponent()
            .appendingPathComponent("share/inzone-linux/release.json")
        guard FileManager.default.fileExists(atPath: channel.path),
              FileManager.default.isExecutableFile(atPath: updateTools.path) else {
            updateStage = "unavailable"
            return
        }
        do {
            try updates.start(tools: updateTools, force: force)
            updateStage = "checking"
            updateDetail = ""
        } catch {
            updateStage = force ? "error" : "unavailable"
            updateDetail = error.localizedDescription
        }
    }

    /// Checks now, even when automatic checks are off or this version was skipped.
    public func checkForUpdates() { startUpdateCheck(force: true) }

    /// Stops offering the shown release; a later one is offered again.
    public func skipUpdate() {
        guard !updateVersion.isEmpty else { return }
        DesktopUpdates.save(tools: updateTools, arguments: ["--skip", updateVersion])
        updateStage = "skipped"
    }

    public func setUpdateAutomatic(enabled: Bool) {
        updateAutomatic = enabled
        DesktopUpdates.save(tools: updateTools, arguments: ["--automatic", enabled ? "on" : "off"])
    }

    public func installBundle() {
        guard bundleStage == "available" || bundleStage == "update" || bundleStage == "error",
              bundleContext.isBundle, !bundleContext.runningFromInstalledCopy,
              setupStage != "running", systemRepairStage != "running", !busy else { return }
        bundleWasFresh = bundleContext.installedVersion == nil
        bundleDetail = ""
        do {
            try bundle.start(context: bundleContext)
            bundleStage = "running"
        } catch {
            bundleStage = "error"
            bundleDetail = error.localizedDescription
        }
    }

    /// Starts the installed copy; QML quits this window when it returns true.
    public func launchInstalled() -> Bool {
        guard bundleStage == "done" else { return false }
        return DesktopBundle.launchInstalled(context: bundleContext, openSetup: bundleWasFresh)
    }

    public func installerDirectory(path: String) -> String { DesktopSetup.directory(path) }

    public func dismissSetupConfirmation() {
        if setupStage == "confirm" { setupStage = "idle" }
    }

    public func checkSystemFiles() { startSystemRepair(request: false) }

    public func repairSystemFiles() {
        guard systemRepairStage == "required", setupStage != "running", bundleStage != "running", !busy else { return }
        startSystemRepair(request: true)
    }

    private func startSystemRepair(request: Bool) {
        guard systemRepairStage != "checking", systemRepairStage != "running" else { return }
        do {
            if try systemRepair.start(request: request) {
                systemRepairStage = request ? "running" : "checking"
                if !request { systemRepairDetail = "" }
            }
        } catch {
            systemRepairStage = "error"
            systemRepairDetail = "The system repair helper could not start. Reinstall the inzone-linux package."
        }
    }

    public func startSetup(path: String, confirmed: Bool) {
        guard setupStage != "running", systemRepairStage != "running", bundleStage != "running", !busy,
              !confirmed || setupStage == "confirm" else { return }
        setupDetail = ""
        do {
            try setup.start(path: path, confirmed: confirmed)
            setupStage = "running"
        } catch {
            setupStage = "error"
            setupDetail = error.localizedDescription
        }
    }

    public func refresh() {
        guard !busy, !refreshing else { return }
        submit(method: "GetState", first: "", second: "", value: 0)
    }

    public func invoke(method: String, first: String, second: String, value: Int) {
        guard !busy else { return }
        guard let number = Int32(exactly: value) else {
            errorMessage = "The requested value is outside the supported range."
            return
        }
        let methods: Set<String> = [
            "ActivateProfile", "SetProfileOptions", "SetDeviceField", "SetHostField",
            "CreateProfile", "RenameProfile", "DeleteProfile", "ApplyPreset",
            "BindApplication", "RemoveApplication", "SetAutomationEnabled",
        ]
        guard methods.contains(method) else {
            errorMessage = "The requested operation is not supported."
            return
        }
        errorMessage = ""
        notice = ""
        connectionError = false
        submit(method: method, first: first, second: second, value: number)
    }

    public func dismissMessage() {
        errorMessage = ""
        notice = ""
    }

    public func poll() {
        if let result = bundle.result() {
            bundleContext = DesktopBundle.context()
            bundleDetail = result.detail
            bundleStage = result.stage
            if bundleAutomatic {
                bundleAutomatic = false
                if result.stage == "done" { notice = "INZONE was updated to \(bundleVersion)." }
                else { errorMessage = "The automatic update stopped: \(result.detail)" }
            }
        }
        if let outcome = updates.result() {
            if let automatic = outcome.automatic { updateAutomatic = automatic }
            if let release = outcome.release {
                updateVersion = release.version
                updateNotes = release.notes
                updateURL = release.url
                updatePublished = release.published
            }
            updateDetail = outcome.detail
            // Automatic checks fail quietly; only a requested check reports an error.
            updateStage = outcome.status == "error" && !outcome.forced ? "idle" : outcome.status
        }
        if let result = systemRepair.result() {
            systemRepairStage = result.stage
            systemRepairDetail = result.detail
        }
        if let result = setup.result() {
            setupDetail = result.detail
            setupStage = result.stage
            if result.stage == "done" { refresh() }
        }
        // Qt owns the Linux main loop, so QML invokes this method on the UI thread.
        guard let reply = worker.takeReply() else { return }
        defer {
            if reply.method == "GetState" {
                refreshing = false
            } else {
                busy = false
                if reply.error != nil { refresh() }
            }
        }
        if let error = reply.error {
            errorMessage = error
            if reply.method == "GetState" {
                connected = false
                connectionError = true
            }
            return
        }
        guard let state = reply.state, let data = state.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["version"] as? Int == 1 else {
            errorMessage = "The INZONE service returned an unsupported state response."
            connected = false
            connectionError = true
            return
        }
        stateJSON = state
        connected = true
        if connectionError {
            errorMessage = ""
            connectionError = false
        }
        if reply.method != "GetState" {
            notice = "Changes applied."
        }
    }

    private func submit(method: String, first: String, second: String, value: Int32) {
        if method == "GetState" {
            refreshing = true
        } else {
            busy = true
        }
        worker.submit(DesktopRequest(method: method, first: first, second: second, value: value))
    }
}
