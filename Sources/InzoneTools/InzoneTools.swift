import Foundation
import Glibc
import InzoneCore
import InzoneToolsCore
import InzoneDiagnostics

@main
struct InzoneToolsCommand {
    static let help = """
    Usage: inzone-tools COMMAND [OPTIONS]

    fetch               Download, verify, extract, and decode the pinned Sony assets
      --installer FILE --offline --download-only --ilspycmd FILE
      The installed command checks the setup cache and the desktop Downloads folder, then downloads from Sony.
      Use --repository DIRECTORY to read a checkout's catalog and write its assets there.
      EQ tables and presets are read from managed metadata; .NET is not required.
      --ilspycmd also writes decompiled sources for review; it must be a trusted local ELF64 executable.
    export-filters PAYLOAD DESTINATION
                        Decode a local Sony HKI/BA filter bank
    export-eq           Extract the Sony 10-band equalizer coefficient tables
    export-presets      Extract Sony presets and immersive equalizer sections
      --payload DIRECTORY --output DIRECTORY [--decompiled DIRECTORY]
      Reads managed metadata by default; --decompiled parses ILSpy sources instead.
    export-inventory    Inventory non-account managed sources and catalog firmware artifacts
      --payload DIRECTORY --output FILE [--decompiled DIRECTORY]
    plugin-digest       Print the built DSP plugin SHA-256 for a bound installation
    udev-rule-digest    Print the udev rule SHA-256 for a bound installation
    disassemble START END [--input FILE]
                        Print an existing disassembly between hexadecimal RVAs
    setup               Initialize desktop-user configuration from an installed package
      --auto [--force] | --assets-from DIRECTORY | --installer FILE [--force] | --download
      --home DIRECTORY --resources DIRECTORY
      --assets-from requires prepared assets/ and analysis/payload/ directories.
      --auto finds a verified local installer or downloads the pinned release. --installer selects a specific EXE.
      --force confirms an existing installation may be updated with --auto or --installer.
      --download obtains and extracts the pinned assets.
      Setup does not restart audio or replace a user-installed CLI.
    install-bundle      Install this portable bundle for the desktop user under ~/.local (no root)
      --bundle DIRECTORY --home DIRECTORY --restart-audio --no-desktop-entry
      Adds launchers, the menu entry, D-Bus activation, the control unit and a PipeWire LADSPA_PATH drop-in.
      --restart-audio restarts PipeWire when the LADSPA_PATH drop-in changed.
      --no-desktop-entry leaves the menu entry to an AppImage manager such as Gear Lever.
    check-update        Look for a newer release on GitHub and print the result as JSON
      --force --skip VERSION --automatic on|off --home DIRECTORY
      Builds name their release repository in share/inzone-linux/release.json; others print "unavailable".
      Without --force nothing is fetched when automatic checks are off, and a skipped version is reported
      as "skipped". --skip and --automatic only save the choice in ~/.config/inzone-h9-ii/updates.json.
    install-udev-rule   Install the headset udev rule through pkexec (one administrator prompt)
      --check prints installed or missing without changing anything.
    install-all         Install user files, then hand sealed executable and source snapshots to sudo
      --home DIRECTORY --binary FILE --payload DIRECTORY
    install             Install application files and configuration for the current user
      --home DIRECTORY --binary FILE --payload DIRECTORY --expected-plugin-sha256 SHA256
    install-system      Install the udev rule and system LADSPA plugin
      --staging-root DIRECTORY | --plugin-procfd PROC_FD --udev-rule-procfd PROC_FD
      --expected-plugin-sha256 SHA256 --expected-udev-rule-sha256 SHA256
    diagnose-impulse     Verify impulses through a private PipeWire instance
    diagnose-sfx        Compare DSP samples in a private PipeWire instance
      --indices 3,18,32
    diagnose-live-profiles
                        Verify profiles in the active desktop audio session
    diagnose-live-automation
                        Verify process association in the active desktop audio session

    Commands accept --repository DIRECTORY by default; live install-system rejects it.
    Live system installation requires root; staged system installation rejects root.
    Live diagnostics temporarily change audio profiles and restore previous state.
    """

    static func main() async {
        do { try await execute(Array(CommandLine.arguments.dropFirst())) }
        catch let confirmation as SetupConfirmationRequired {
            FileHandle.standardError.write(Data((confirmation.localizedDescription + "\n").utf8))
            exit(SetupConfirmationRequired.exitStatus)
        }
        catch {
            let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            let escapedMessage = TerminalOutput.escaped(message, preservingNewlines: false)
            FileHandle.standardError.write(Data((escapedMessage + "\n").utf8))
            exit(1)
        }
    }

    static func execute(_ arguments: [String]) async throws {
        guard let command = arguments.first, !["--help", "-h", "help"].contains(command),
              !arguments.dropFirst().contains("--help"), !arguments.dropFirst().contains("-h") else {
            print(help)
            return
        }
        let options = try ToolArguments(Array(arguments.dropFirst()))
        let repository = options.url("repository") ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let executable = URL(fileURLWithPath: "/proc/self/exe").resolvingSymlinksInPath()
        let packageResources = PackagedSetupOptions.resourceDirectory(executable: executable)
        let paths = InzonePaths(home: options.url("home") ?? InzonePaths().home)
        let payload = options.url("payload") ?? repository.appendingPathComponent("analysis/payload")
        let decompiled = options.url("decompiled") ?? repository.appendingPathComponent("analysis/decompiled")
        let destination = options.url("output") ?? repository.appendingPathComponent("assets")

        switch command {
        case "fetch":
            try options.validate(values: ["repository", "installer", "ilspycmd"], switches: ["offline", "download-only"])
            let checkout = FileManager.default.fileExists(atPath: repository.appendingPathComponent("Package.swift").path)
                && FileManager.default.fileExists(atPath: repository.appendingPathComponent("evidence/installer.json").path)
            let installer = options.url("installer")
            let offline = options.switches.contains("offline")
            let downloadOnly = options.switches.contains("download-only")
            let decompiler = options.url("ilspycmd")
            if options.values["repository"] != nil || (checkout && !FileManager.default.fileExists(atPath: packageResources.path)) {
                try await AssetFetcher(options: AssetFetchOptions(repository: repository, installer: installer,
                    offline: offline, downloadOnly: downloadOnly, decompiler: decompiler)).run()
            } else {
                let cache = try PackagedAssetCache(resources: packageResources, home: paths.home)
                try await cache.fetch(installer: installer, offline: offline, downloadOnly: downloadOnly, decompiler: decompiler)
            }
        case "export-filters":
            try options.validate(values: ["repository"], positionalCount: 2)
            try FilterBank.export(payload: ToolArguments.path(options.positional[0]),
                                  destination: ToolArguments.path(options.positional[1]))
        case "export-eq", "export-presets":
            try options.validate(values: ["repository", "payload", "decompiled", "output"])
            switch (command == "export-eq", options.url("decompiled") != nil) {
            case (true, true): try AssetExport.equalizerTables(payload: payload, decompiled: decompiled, destination: destination)
            case (true, false): try AssetExport.equalizerTables(payload: payload, destination: destination)
            case (false, true): try AssetExport.presets(payload: payload, decompiled: decompiled, destination: destination)
            case (false, false): try AssetExport.presets(payload: payload, destination: destination)
            }
            let escapedDestination = TerminalOutput.escaped(destination.path, preservingNewlines: false)
            print("Exported \(command == "export-eq" ? "equalizer tables" : "Sony presets") to \(escapedDestination).")
        case "export-inventory":
            try options.validate(values: ["repository", "payload", "decompiled", "output"])
            let output = options.url("output") ?? repository.appendingPathComponent("analysis/reverse-engineering-inventory.json")
            let explicitDecompiled = options.url("decompiled") == nil ? nil : decompiled
            try AssetExport.reverseEngineeringInventory(
                payload: payload, decompiled: explicitDecompiled,
                decompilerVersion: explicitDecompiled == nil ? nil : AssetFetcher.decompilerVersion, destination: output
            )
            print("Exported reverse-engineering inventory to \(TerminalOutput.escaped(output.path, preservingNewlines: false)).")
        case "disassemble":
            try options.validate(values: ["repository", "input"], positionalCount: 2)
            func address(_ text: String) throws -> UInt64 {
                let digits = text.lowercased().hasPrefix("0x") ? String(text.dropFirst(2)) : text
                guard let value = UInt64(digits, radix: 16) else { throw InzoneError.message("RVAs must be hexadecimal integers.") }
                return value
            }
            print(try AssetExport.disassemble(
                input: options.url("input") ?? repository.appendingPathComponent("analysis/virtualizer.asm"),
                start: address(options.positional[0]), end: address(options.positional[1])
            ), terminator: "")
        case "plugin-digest":
            try options.validate(values: ["repository"])
            print(try Digests.sha256(file: repository.appendingPathComponent("native/inzone_dsp.so")))
        case "udev-rule-digest":
            try options.validate(values: ["repository"])
            print(try Digests.sha256(file: repository.appendingPathComponent("configs/udev/70-inzone-h9-ii.rules")))
        case "setup":
            try options.validate(values: ["home", "resources", "assets-from", "installer"], switches: ["auto", "download", "force"])
            try await PackagedSetup(options: PackagedSetupOptions(
                resources: options.url("resources") ?? packageResources,
                binary: BundleLayout.stableExecutable(
                    executable.deletingLastPathComponent().appendingPathComponent("inzone-profile"), home: paths.home
                ),
                home: paths.home, assetsFrom: options.url("assets-from"), download: options.switches.contains("download"),
                installer: options.url("installer"), force: options.switches.contains("force"), automatic: options.switches.contains("auto")
            )).run()
            print("Initialized INZONE desktop-user configuration. Audio services were not restarted.")
            print("Reconnect the USB dongle if needed, then apply a profile with inzone-profile.")
            if let problem = AudioStackRequirements.problem(runner: SystemCommandRunner()) {
                print("Warning: " + problem)
            }
        case "install-bundle":
            try options.validate(values: ["home", "bundle"], switches: ["restart-audio", "no-desktop-entry"])
            let bundle = options.url("bundle") ?? executable.deletingLastPathComponent().deletingLastPathComponent()
            let result = try BundleInstaller(
                options: BundleInstallOptions(
                    bundle: bundle, home: paths.home, restartAudio: options.switches.contains("restart-audio"),
                    desktopEntry: !options.switches.contains("no-desktop-entry")
                ),
                activatesSession: shouldRefreshInstalledAudioServices(paths: paths)
            ).run()
            let root = BundleLayout.current(home: paths.home)
            print("Installed INZONE \(result.version) in \(TerminalOutput.escaped(root.path, preservingNewlines: false)).")
            for file in result.changedFiles { print("Updated ~/\(TerminalOutput.escaped(file, preservingNewlines: false))") }
            if let backup = result.backup {
                print("Previous files were saved in \(TerminalOutput.escaped(backup.path, preservingNewlines: false)).")
            }
            if result.audioRestarted { print("Restarted PipeWire to load the LADSPA search path.") }
            if result.audioRestartNeeded { print("Restart PipeWire or log out and back in before using output EQ or microphone AGC.") }
            if !UdevRuleInstaller.isInstalled() { print("Next: inzone-tools install-udev-rule (administrator prompt).") }
        case "check-update":
            try options.validate(values: ["home", "skip", "automatic"], switches: ["force"])
            var preferences = UpdatePreferences.load(paths: paths)
            if options.values["skip"] != nil || options.values["automatic"] != nil {
                guard !options.switches.contains("force") else {
                    throw InzoneError.message("--force cannot be combined with --skip or --automatic.")
                }
                if let version = options.values["skip"] {
                    guard UpdateChecker.isVersion(version) else { throw InzoneError.message("--skip needs a version number.") }
                    preferences.skipped = version
                }
                if let automatic = options.values["automatic"] {
                    guard ["on", "off"].contains(automatic) else { throw InzoneError.message("--automatic takes on or off.") }
                    preferences.automatic = automatic == "on"
                }
                try preferences.save(paths: paths)
                print("Saved update preferences.")
                return
            }
            let result = try await UpdateChecker.check(
                channel: ReleaseChannel.load(executable: executable), preferences: preferences,
                force: options.switches.contains("force"), fetch: UpdateChecker.fetch
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            print(String(decoding: try encoder.encode(result), as: UTF8.self))
        case "install-udev-rule":
            try options.validate(values: [], switches: ["check"])
            if options.switches.contains("check") {
                print(UdevRuleInstaller.isInstalled() ? "installed" : "missing")
                return
            }
            guard Glibc.geteuid() != 0 else {
                throw InzoneError.message("Run install-udev-rule as the desktop user; it asks for administrator rights itself.")
            }
            if UdevRuleInstaller.isInstalled() {
                print("The INZONE udev rule is already installed.")
                return
            }
            try UdevRuleInstaller.install()
            print("Installed the INZONE udev rule. Reconnect the USB dongle if the headset is not detected.")
        case "install-all":
            try options.validate(values: ["repository", "home", "binary", "payload"])
            let legacyDSPWasActive = try hasLegacyDaemonDSP(paths: paths)
            let output = try InstallCoordinator(options: InstallCoordinatorOptions(
                repository: repository,
                home: paths.home,
                binary: options.url("binary") ?? repository.appendingPathComponent(".build/release/inzone-profile"),
                payload: options.url("payload")
            )).run()
            if shouldRefreshInstalledAudioServices(paths: paths) {
                try refreshInstalledAudioServices(migrateLegacyDSP: legacyDSPWasActive)
            }
            let escapedHome = TerminalOutput.escaped(paths.home.path, preservingNewlines: false)
            print("Installed inzone-profile for \(escapedHome).")
            print("In the desktop user session, reconnect the USB dongle and run: inzone-profile surround")
            print(output, terminator: "")
        case "install":
            try options.validate(values: ["repository", "home", "binary", "payload", "expected-plugin-sha256"])
            let legacyDSPWasActive = try hasLegacyDaemonDSP(paths: paths)
            guard let expectedPluginSHA256 = options.values["expected-plugin-sha256"] else {
                throw InzoneError.message("install requires --expected-plugin-sha256 from plugin-digest.")
            }
            guard Glibc.geteuid() != 0 else {
                throw InzoneError.message("The user installation phase must not run as root.")
            }
            try Installer(options: InstallOptions(
                repository: repository, home: paths.home,
                binary: options.url("binary") ?? repository.appendingPathComponent(".build/release/inzone-profile"),
                payload: options.url("payload"), expectedPluginSHA256: expectedPluginSHA256
            )).run()
            if shouldRefreshInstalledAudioServices(paths: paths) {
                try refreshInstalledAudioServices(migrateLegacyDSP: legacyDSPWasActive)
            }
            let escapedHome = TerminalOutput.escaped(paths.home.path, preservingNewlines: false)
            print("Installed inzone-profile for \(escapedHome).")
            print("In the desktop user session, reconnect the USB dongle and run: inzone-profile surround")
        case "install-system":
            try options.validate(values: [
                "repository", "staging-root", "plugin-procfd", "udev-rule-procfd",
                "expected-plugin-sha256", "expected-udev-rule-sha256",
            ])
            guard let expectedPluginSHA256 = options.values["expected-plugin-sha256"] else {
                throw InzoneError.message("install-system requires --expected-plugin-sha256 from plugin-digest.")
            }
            guard let expectedUdevRuleSHA256 = options.values["expected-udev-rule-sha256"] else {
                throw InzoneError.message("install-system requires --expected-udev-rule-sha256 from udev-rule-digest.")
            }
            let stagingRoot = options.url("staging-root")
            let effectiveUserID = Glibc.geteuid()
            let systemOptions: SystemInstallOptions
            if stagingRoot == nil {
                guard effectiveUserID == 0 else {
                    throw InzoneError.message("The live system installation phase must run as root.")
                }
                try SealedExecutable.requireCurrentProcessSealed()
                guard options.values["repository"] == nil,
                      let pluginProcFD = options.values["plugin-procfd"],
                      let udevRuleProcFD = options.values["udev-rule-procfd"] else {
                    throw InzoneError.message(
                        "Live install-system requires --plugin-procfd and --udev-rule-procfd and rejects --repository."
                    )
                }
                systemOptions = SystemInstallOptions(
                    pluginSource: URL(fileURLWithPath: pluginProcFD),
                    udevRuleSource: URL(fileURLWithPath: udevRuleProcFD),
                    expectedPluginSHA256: expectedPluginSHA256,
                    expectedUdevRuleSHA256: expectedUdevRuleSHA256
                )
            } else {
                guard effectiveUserID != 0 else {
                    throw InzoneError.message("The staged system installation phase must not run as root.")
                }
                guard options.values["plugin-procfd"] == nil, options.values["udev-rule-procfd"] == nil else {
                    throw InzoneError.message("Staged install-system rejects live procfd source options.")
                }
                systemOptions = SystemInstallOptions(
                    repository: repository, stagingRoot: stagingRoot,
                    expectedPluginSHA256: expectedPluginSHA256,
                    expectedUdevRuleSHA256: expectedUdevRuleSHA256
                )
            }
            try SystemInstaller(options: systemOptions).run()
            print("Installed the INZONE system udev rule and LADSPA plugin.")
        case "diagnose-impulse":
            try options.validate(values: ["repository"])
            try DiagnosticPrerequisites.requirePrograms(["pipewire", "pw-cli", "pw-cat", "pw-dump", "pw-link"])
            print(try JSONSupport.encode(PipeWireDiagnostics.runImpulse(repository: repository)))
        case "diagnose-sfx":
            try options.validate(values: ["repository", "home", "indices"])
            try DiagnosticPrerequisites.requirePrograms(["pipewire", "pw-cli", "pw-cat", "pw-dump", "pw-link"])
            let indices: [Int]
            if let selected = options.values["indices"] {
                let components = selected.split(separator: ",", omittingEmptySubsequences: false)
                indices = try components.map {
                    guard let value = Int($0), value >= 0 else { throw InzoneError.message("Indices must be comma-separated nonnegative integers.") }
                    return value
                }
            } else { indices = [3, 18, 32] }
            print(try JSONSupport.encode(PipeWireDiagnostics.runSFX(repository: repository, paths: paths, indices: indices)))
        case "diagnose-live-profiles":
            try options.validate(values: ["repository", "home"])
            try DiagnosticPrerequisites.requirePrograms(["systemctl", "pactl", "pw-cat", "pw-cli", "pw-dump"])
            try LiveProfiles.run(paths: paths, repository: repository)
        case "diagnose-live-automation":
            try options.validate(values: ["repository", "home"])
            try DiagnosticPrerequisites.requirePrograms(["systemctl", "pactl", "pw-dump"])
            try LiveAutomation.run(paths: paths, repository: repository)
        default:
            throw InzoneError.message("Unknown tools command: \(command). Use --help.")
        }
    }

    private static func hasLegacyDaemonDSP(paths: InzonePaths) throws -> Bool {
        guard FileManager.default.fileExists(atPath: paths.legacyDSPProfile.path) else { return false }
        let configuration = try String(contentsOf: paths.legacyDSPProfile, encoding: .utf8)
        return configuration.contains("libpipewire-module-filter-chain")
    }

    private static func shouldRefreshInstalledAudioServices(paths: InzonePaths) -> Bool {
        guard ProcessInfo.processInfo.environment["XDG_RUNTIME_DIR"] != nil,
              let account = Glibc.getpwuid(Glibc.geteuid()) else { return false }
        let accountHome = URL(fileURLWithPath: String(cString: account.pointee.pw_dir))
        return paths.home.resolvingSymlinksInPath() == accountHome.resolvingSymlinksInPath()
    }

    private static func refreshInstalledAudioServices(migrateLegacyDSP: Bool) throws {
        let runner = SystemCommandRunner()
        do {
            _ = try runner.run(["systemctl", "--user", "daemon-reload"], input: nil, timeout: 30)
            if migrateLegacyDSP {
                // Existing daemon-owned filter modules remain loaded until the main PipeWire process restarts.
                _ = try runner.run([
                    "systemctl", "--user", "restart", "pipewire.service", "wireplumber.service",
                    "pipewire-pulse.service",
                ], input: nil, timeout: 30)
            }
        } catch {
            throw InzoneError.message(
                "User installation completed, but audio service activation failed: \(error.localizedDescription)"
            )
        }
    }
}

struct ToolArguments {
    var values: [String: String] = [:]
    var switches: Set<String> = []
    var positional: [String] = []

    init(_ arguments: [String]) throws {
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            if argument == "--" {
                positional.append(contentsOf: arguments.dropFirst(index + 1))
                break
            }
            if argument.hasPrefix("--") {
                let parts = argument.dropFirst(2).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let key = String(parts[0])
                guard values[key] == nil && !switches.contains(key) else {
                    throw InzoneError.message("Duplicate option: --\(key).")
                }
                if ["offline", "download-only", "download", "auto", "force", "restart-audio", "no-desktop-entry", "check"].contains(key), parts.count == 1 { switches.insert(key) }
                else if parts.count == 2 { values[key] = String(parts[1]) }
                else {
                    index += 1
                    guard index < arguments.count, !arguments[index].hasPrefix("--") else {
                        throw InzoneError.message("Option --\(key) requires a value.")
                    }
                    values[key] = arguments[index]
                }
            } else { positional.append(argument) }
            index += 1
        }
    }

    static func path(_ text: String) -> URL { URL(fileURLWithPath: (text as NSString).expandingTildeInPath) }
    func url(_ key: String) -> URL? { values[key].map(Self.path) }

    func validate(values allowedValues: Set<String>, switches allowedSwitches: Set<String> = [], positionalCount: Int = 0) throws {
        guard Set(values.keys).isSubset(of: allowedValues), switches.isSubset(of: allowedSwitches), positional.count == positionalCount else {
            throw InzoneError.message("Invalid command arguments. Use inzone-tools --help.")
        }
    }
}
