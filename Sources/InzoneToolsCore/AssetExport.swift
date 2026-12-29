import CoreFoundation
import Foundation
import Glibc
import InzoneCore

public struct ManagedSourceTarget: Equatable, Sendable {
    public let typeName: String
    public let featureArea: String

    public init(typeName: String, featureArea: String) {
        self.typeName = typeName
        self.featureArea = featureArea
    }
}

public enum AssetExport {
    public static let equalizerSourceType = "PCWidget.ViewModel.ApoFileCommunication"
    public static let presetSourceType = "PCWidget.ViewModel.SoundQualitySettingsViewModel"

    public static let managedSourceTargets: [ManagedSourceTarget] = [
        .init(typeName: "PCWidget.Communication.AudioControl", featureArea: "audio-routing"),
        .init(typeName: "PCWidget.Communication.AudioDeviceEnumerator", featureArea: "device-identification"),
        .init(typeName: "PCWidget.Communication.HeadsetDeviceTab", featureArea: "device-identification"),
        .init(typeName: "PCWidget.Communication.HeadsetModels", featureArea: "device-identification"),
        .init(typeName: "PCWidget.Communication.HrtfFileExtensions", featureArea: "spatial-audio"),
        .init(typeName: "PCWidget.Communication.HrtfFileNames", featureArea: "spatial-audio"),
        .init(typeName: "PCWidget.Communication.UsbCommunication", featureArea: "device-protocol"),
        .init(typeName: "PCWidget.Communication.UsbPacket", featureArea: "device-protocol"),
        .init(typeName: "PCWidget.Model.DRC", featureArea: "audio-processing"),
        .init(typeName: "PCWidget.Model.EQ_AXIS", featureArea: "equalizer"),
        .init(typeName: "PCWidget.Model.EQ_PRESET", featureArea: "equalizer"),
        .init(typeName: "PCWidget.Model.SoundProfile", featureArea: "profile-management"),
        .init(typeName: "PCWidget.Model.SoundProfileCollection", featureArea: "profile-management"),
        .init(typeName: "PCWidget.Utility.CustomEnumConverter", featureArea: "profile-serialization"),
        .init(typeName: "PCWidget.ViewModel.ADDRESS", featureArea: "device-protocol"),
        .init(typeName: equalizerSourceType, featureArea: "audio-processing"),
        .init(typeName: "PCWidget.ViewModel.ApoFileParam", featureArea: "audio-processing"),
        .init(typeName: "PCWidget.ViewModel.BATTERY_STATUS", featureArea: "device-status"),
        .init(typeName: "PCWidget.ViewModel.EVENT_ID", featureArea: "device-protocol"),
        .init(typeName: "PCWidget.ViewModel.EVENT_TYPE", featureArea: "device-protocol"),
        .init(typeName: "PCWidget.ViewModel.GUIDANCE_SETTING", featureArea: "device-settings"),
        .init(typeName: "PCWidget.ViewModel.HCI_PACKET_TYPE", featureArea: "device-protocol"),
        .init(typeName: "PCWidget.ViewModel.HciCommandPacket", featureArea: "device-protocol"),
        .init(typeName: "PCWidget.ViewModel.HciCommunication", featureArea: "device-protocol"),
        .init(typeName: "PCWidget.ViewModel.HciEventPacket", featureArea: "device-protocol"),
        .init(typeName: "PCWidget.ViewModel.HciPacket", featureArea: "device-protocol"),
        .init(typeName: "PCWidget.ViewModel.HciPacketBase", featureArea: "device-protocol"),
        .init(typeName: "PCWidget.ViewModel.HeadsetParam", featureArea: "device-settings"),
        .init(typeName: "PCWidget.ViewModel.HeadsetSettingsViewModel", featureArea: "device-settings"),
        .init(typeName: "PCWidget.ViewModel.HidDevice", featureArea: "device-protocol"),
        .init(typeName: "PCWidget.ViewModel.MODEL_ID", featureArea: "device-identification"),
        .init(typeName: "PCWidget.ViewModel.MODE_BT_STARTUP", featureArea: "device-settings"),
        .init(typeName: "PCWidget.ViewModel.NC_SETTING", featureArea: "device-settings"),
        .init(typeName: "PCWidget.ViewModel.NC_STARTUP_MODE", featureArea: "device-settings"),
        .init(typeName: "PCWidget.ViewModel.PcWidgetCommunication", featureArea: "device-protocol"),
        .init(typeName: "PCWidget.ViewModel.SerialPortWrapper", featureArea: "device-protocol"),
        .init(typeName: presetSourceType, featureArea: "profile-management"),
        .init(typeName: "PCWidget.ViewModel.VP_LANG", featureArea: "device-settings"),
        .init(typeName: "PCWidget.ViewModel.YamlType", featureArea: "audio-processing"),
    ]

    public static let featurePayloadNames = [
        "control.yaml",
        "downmix.hki",
        "inzonehub.dll",
        "inzonevirtualizer.dll",
        "shp_for_game_v2.0_512tap.hki",
        "wh_g910n_standard.ba",
    ]

    static let knownVendorFirmwareArtifactNames: Set<String> = [
        "blhost.exe",
        "earbudsfwupdate.dll",
        "fwupdate_headset.dll",
        "fwupdate_monitor.dll",
        "fwupdatesharedlib.dll",
        "glflash_v1.39.fl",
        "glhubupdatetoolcli.exe",
        "hidfwupdate_headset.dll",
        "hidfwupdate_headset_hdx2987.",
        "keyboardmousefwupdatedll.dll",
        "update.bat",
        "updatehub.bat",
        "updatemt9052.bat",
        "updatescaler.bat",
        "wf_g700n_param.bin",
    ]

    private static let presetNames = ["FLAT", "FPS1", "FPS2", "FPS3", "IMMERSION_FLAT", "BASS_BOOST", "MUSIC_VIDEO"]
    private static let equalizerFields = ["31_5Hz", "63Hz", "125Hz", "250Hz", "500Hz", "1kHz", "2kHz", "4kHz", "8kHz", "16kHz"]

    /// Reads the EQ tables from the managed assembly's IL without decompiling it.
    public static func equalizerTables(payload: URL, destination: URL) throws {
        let assembly = try ManagedAssembly(contentsOf: payload.appendingPathComponent("inzonehub.dll"))
        try writeEqualizerTables(ManagedAssetReader.equalizerTables(assembly), payload: payload, destination: destination)
    }

    public static func equalizerTables(payload: URL, decompiled: URL, destination: URL) throws {
        let source = try readText(decompiled.appendingPathComponent(equalizerSourceType + ".decompiled.cs"))
        let expression = #"decimal\[,] Table(\w+) = new decimal\[25, 7\]\s*\{(.*?)\n\s*\};"#
        var tables = [String: [[Double]]]()
        for match in try matches(expression, in: source, options: [.dotMatchesLineSeparators]) {
            let name = match[0]
            let rows = try matches(#"\{([^{}]+)\}"#, in: match[1]).map { row in
                try row[0].components(separatedBy: ",").map { column in
                    var text = column.trimmingCharacters(in: .whitespacesAndNewlines)
                    if text.hasSuffix("m") { text.removeLast() }
                    guard let value = Double(text), value.isFinite else {
                        throw InzoneError.message("Unexpected Sony EQ table: invalid coefficient in \(name).")
                    }
                    return value
                }
            }
            guard tables.updateValue(rows, forKey: name) == nil else {
                throw InzoneError.message("Unexpected duplicate Sony EQ table: \(name).")
            }
        }
        try writeEqualizerTables(tables, payload: payload, destination: destination)
    }

    private static func writeEqualizerTables(_ tables: [String: [[Double]]], payload: URL, destination: URL) throws {
        for (name, rows) in tables {
            guard rows.count == 25, rows.enumerated().allSatisfy({ index, row in
                row.count == 7 && row[0] == Double(12 - index)
            }) else { throw InzoneError.message("Unexpected Sony EQ table: \(name) must contain 25 ordered seven-column rows.") }
        }
        guard tables.count == 10 else { throw InzoneError.message("Expected ten Sony EQ bands.") }
        let result: [String: Any] = [
            "managed_dll_sha256": try Digests.sha256(Data(contentsOf: payload.appendingPathComponent("inzonehub.dll"))),
            "rate": 48000,
            "tables": tables,
        ]
        try write(result, name: "sony-eq-tables.json", destination: destination)
    }

    /// Reads the preset gains from the managed assembly's IL without decompiling it.
    public static func presets(payload: URL, destination: URL) throws {
        let assembly = try ManagedAssembly(contentsOf: payload.appendingPathComponent("inzonehub.dll"))
        let cases = try ManagedAssetReader.presetGains(assembly)
        let gains = try Dictionary(uniqueKeysWithValues: presetNames.map { name -> (String, [Int]) in
            (name, try equalizerFields.map { field in
                guard let gain = cases[name]?["EQGain_" + field] else {
                    throw InzoneError.message("Missing integer EQ gain for \(name): \(field).")
                }
                return gain
            })
        })
        try writePresets(gains, payload: payload, destination: destination)
    }

    public static func presets(payload: URL, decompiled: URL, destination: URL) throws {
        let source = try readText(decompiled.appendingPathComponent(presetSourceType + ".decompiled.cs"))
        var gainsByPreset = [String: [Int]]()
        for name in presetNames {
            let marker = "case EQ_PRESET." + name + ":"
            guard let range = source.range(of: marker, options: .backwards),
                  let end = source.range(of: "break;", range: range.upperBound..<source.endIndex) else {
                throw InzoneError.message("Missing Sony preset case: \(name).")
            }
            let body = String(source[range.upperBound..<end.lowerBound])
            let gains = try equalizerFields.map { field in
                let pattern = "EQGain_" + NSRegularExpression.escapedPattern(for: field) + #" = (-?\d+);"#
                guard let match = try matches(pattern, in: body).first, let gain = Int(match[0]) else {
                    throw InzoneError.message("Missing integer EQ gain for \(name): \(field).")
                }
                return gain
            }
            gainsByPreset[name] = gains
        }
        try writePresets(gainsByPreset, payload: payload, destination: destination)
    }

    private static func writePresets(_ gainsByPreset: [String: [Int]], payload: URL, destination: URL) throws {
        var presets = [String: [String: Any]]()
        for name in presetNames {
            guard let gains = gainsByPreset[name], gains.count == equalizerFields.count,
                  gains.allSatisfy({ (-12...12).contains($0) }) else {
                throw InzoneError.message("Missing or invalid Sony preset gains: \(name).")
            }
            presets[name.lowercased()] = [
                "eq": gains,
                "sound_mode": name == "IMMERSION_FLAT" ? "immersive" : "standard",
                "output_alc": name != "FLAT",
                "eq_enable": name != "FLAT" && name != "IMMERSION_FLAT",
                "base_eq": false,
            ]
        }
        let control = payload.appendingPathComponent("control.yaml")
        let rawControl = try Data(contentsOf: control)
        let controlText = try text(rawControl, path: control)
        guard let marker = controlText.range(of: "mode_equalizer:") else {
            throw InzoneError.message("Missing mode_equalizer section in control.yaml.")
        }
        var mode = String(controlText[marker.upperBound...])
        if let end = mode.range(of: "\nequalizer:") { mode = String(mode[..<end.lowerBound]) }
        if let parameters = mode.range(of: "params:") { mode = String(mode[..<parameters.lowerBound]) }
        let fields = ["b0", "b1", "b2", "a1", "a2"]
        var columns = [String: [Double]]()
        for field in fields {
            guard let match = try matches("- " + field + #": (\[[^\]]+\])"#, in: mode).first,
                  let values = try JSONSupport.decode(Data(match[0].utf8)) as? [NSNumber], values.count >= 10,
                  values.allSatisfy({ CFGetTypeID($0) != CFBooleanGetTypeID() && $0.doubleValue.isFinite }) else {
                throw InzoneError.message("Missing or invalid mode_equalizer coefficient column: \(field).")
            }
            columns[field] = values.map(\.doubleValue)
        }
        // Native Equalizer::SetParameters gives the coefficient arrays precedence over parameter arrays.
        let coefficients = (0..<10).map { index in fields.map { columns[$0]![index] } }
        let result: [String: Any] = [
            "managed_dll_sha256": try Digests.sha256(Data(contentsOf: payload.appendingPathComponent("inzonehub.dll"))),
            "control_yaml_sha256": Digests.sha256(rawControl),
            "rate": 48000,
            "presets": presets,
            "immersive_coefficients": coefficients,
        ]
        try write(result, name: "sony-presets.json", destination: destination)
    }

    public static func reverseEngineeringInventory(
        payload: URL, decompiled: URL?, decompilerVersion: String?, destination: URL
    ) throws {
        let assembly = decompiled == nil ? try ManagedAssembly(contentsOf: payload.appendingPathComponent("inzonehub.dll")) : nil
        let managedSources = try managedSourceTargets.map { target -> [String: Any] in
            guard let decompiled else {
                // Without decompiled sources, record that each reviewed type is present in the assembly.
                let parts = target.typeName.split(separator: ".")
                _ = try assembly!.typeDef(namespace: parts.dropLast().joined(separator: "."), name: String(parts.last!))
                return ["feature_area": target.featureArea, "type": target.typeName]
            }
            let name = target.typeName + ".decompiled.cs"
            let file = decompiled.appendingPathComponent(name)
            let artifact = try regularFileArtifact(file, description: "decompiled source")
            guard artifact.size > 0 else {
                throw InzoneError.message("Decompiled source is empty: \(name)")
            }
            return [
                "feature_area": target.featureArea,
                "file": name,
                "sha256": artifact.sha256,
                "size": artifact.size,
                "type": target.typeName,
            ]
        }
        let sourceArtifacts = try featurePayloadNames.map { name -> [String: Any] in
            let file = payload.appendingPathComponent(name)
            let artifact = try regularFileArtifact(file, description: "feature payload")
            return ["file": name, "sha256": artifact.sha256, "size": artifact.size]
        }
        let firmwareArtifacts = try FileManager.default.contentsOfDirectory(
            at: payload, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        ).filter { isFirmwareArtifact($0.lastPathComponent) }.sorted {
            $0.lastPathComponent < $1.lastPathComponent
        }.map { file -> [String: Any] in
            let artifact = try regularFileArtifact(file, description: "firmware artifact")
            return [
                "file": file.lastPathComponent,
                "policy": "catalog-only-do-not-execute",
                "sha256": artifact.sha256,
                "size": artifact.size,
            ]
        }
        var result: [String: Any] = [
            "firmware_artifacts": firmwareArtifacts,
            "firmware_policy": "version-query-and-static-catalog-only",
            "managed_sources": managedSources,
            // Version 2: managed_sources entries carry file, sha256 and size only with decompiled
            // sources, recorded under "decompiler"; otherwise "extractor" names the metadata reader.
            "schema_version": 2,
            "scope": "implemented-non-account-features",
            "source_artifacts": sourceArtifacts,
        ]
        if let decompilerVersion, decompiled != nil {
            result["decompiler"] = ["name": "ilspycmd", "version": decompilerVersion]
        } else {
            result["extractor"] = ["name": "inzone-managed-reader", "version": 1]
        }
        try write(result, to: destination)
    }

    public static func disassemble(input: URL, start: UInt64, end: UInt64) throws -> String {
        let imageBase: UInt64 = 0x180000000
        let (startAddress, startOverflow) = start.addingReportingOverflow(imageBase)
        let (endAddress, endOverflow) = end.addingReportingOverflow(imageBase)
        guard !startOverflow, !endOverflow else { throw InzoneError.message("Disassembly RVA is out of range.") }
        let expression = try NSRegularExpression(pattern: #"^\s*([0-9a-f]+):"#)
        var output = [String]()
        for line in try readText(input).components(separatedBy: "\n") {
            guard let match = expression.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                  let range = Range(match.range(at: 1), in: line),
                  let address = UInt64(line[range], radix: 16), address >= startAddress, address < endAddress else { continue }
            let parts = line.components(separatedBy: "\t")
            if parts.count > 2, let instruction = parts.last, instruction != "int3" {
                let escapedInstruction = TerminalOutput.escaped(instruction, preservingNewlines: false)
                output.append(String(line[range]) + " " + escapedInstruction)
            }
        }
        return output.isEmpty ? "" : output.joined(separator: "\n") + "\n"
    }

    private static func matches(_ expression: String, in source: String,
                                options: NSRegularExpression.Options = []) throws -> [[String]] {
        let regularExpression = try NSRegularExpression(pattern: expression, options: options)
        return try regularExpression.matches(in: source, range: NSRange(source.startIndex..., in: source)).map { match in
            try (1..<match.numberOfRanges).map { index in
                guard let range = Range(match.range(at: index), in: source) else {
                    throw InzoneError.message("Incomplete asset extraction match.")
                }
                return String(source[range])
            }
        }
    }

    private static func readText(_ path: URL) throws -> String {
        try text(Data(contentsOf: path), path: path)
    }

    private static func text(_ data: Data, path: URL) throws -> String {
        guard let value = String(data: data, encoding: .utf8) else {
            throw InzoneError.message("Asset source is not UTF-8: \(path.path).")
        }
        return value.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    private static func write(_ value: [String: Any], name: String, destination: URL) throws {
        try write(value, to: destination.appendingPathComponent(name))
    }

    private static func write(_ value: [String: Any], to destination: URL) throws {
        let output = try JSONSupport.encode(value) + "\n"
        try AtomicFile.write(Data(output.utf8), to: destination, permissions: 0o644)
    }

    private static func regularFileArtifact(_ file: URL, description: String) throws -> (size: Int64, sha256: String) {
        let descriptor = Glibc.open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            throw InzoneError.message("Expected a regular \(description): \(file.lastPathComponent)")
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var status = stat()
        guard Glibc.fstat(descriptor, &status) == 0, (status.st_mode & S_IFMT) == S_IFREG else {
            throw InzoneError.message("Expected a regular \(description): \(file.lastPathComponent)")
        }
        return (size: Int64(status.st_size), sha256: try Digests.sha256(fileHandle: handle))
    }

    static func isFirmwareArtifact(_ name: String) -> Bool {
        let value = name.lowercased()
        return value.contains("firmware") || value.contains("fwupdate") || value == "blhost.exe"
            || value == "glhubupdatetoolcli.exe" || value.hasSuffix(".fl") || value.hasSuffix("_param.bin")
            || (value.hasPrefix("update") && value.hasSuffix(".bat"))
    }

    static func isKnownVendorFirmwareArtifact(_ name: String) -> Bool {
        knownVendorFirmwareArtifactNames.contains(name.lowercased())
    }
}
