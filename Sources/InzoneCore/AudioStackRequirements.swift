import Foundation

/// Checks that the session runs an audio stack able to host the INZONE graphs.
///
/// The hardware-node filters rely on audioconvert filter graphs, added in PipeWire 1.4, and the
/// configuration uses the WirePlumber 0.5 format. Older releases, such as Ubuntu 24.04 and Linux
/// Mint 22, start the desktop but silently ignore the processing, so report it instead.
public enum AudioStackRequirements {
    public static let minimumPipeWire = [1, 4, 0]
    public static let minimumWirePlumber = [0, 5, 0]

    /// Returns a user-facing description of every unmet requirement, or nil when none is known.
    /// A version that cannot be read is not reported: the check must never block a working system.
    public static func problem(runner: any CommandRunning) -> String? {
        var problems: [String] = []
        for (program, library, name, minimum) in [
            ("pipewire", "libpipewire", "PipeWire", minimumPipeWire),
            ("wireplumber", "libwireplumber", "WirePlumber", minimumWirePlumber),
        ] {
            let required = minimum.prefix(2).map(String.init).joined(separator: ".")
            let output: String
            do {
                // Absolute, so the runner does not wrap it in a second /usr/bin/env; env exits 127
                // when the program is missing.
                output = try runner.run(["/usr/bin/env", "LC_ALL=C", program, "--version"], input: nil, timeout: 5)
            } catch let error as CommandError where error.status == 127 {
                problems.append("\(name) \(required) or newer is required, but \(name) is not installed.")
                continue
            } catch {
                continue
            }
            guard let version = linkedVersion(in: output, library: library), version.lexicographicallyPrecedes(minimum)
            else { continue }
            let found = version.map(String.init).joined(separator: ".")
            problems.append("\(name) \(required) or newer is required; this system has \(found).")
        }
        guard !problems.isEmpty else { return nil }
        return (problems + ["Audio processing will not work. Use a newer release of your distribution."])
            .joined(separator: " ")
    }

    /// Reads "Linked with libpipewire 1.4.2" from `pipewire --version`, falling back to the
    /// "Compiled with" line when the linked version is absent.
    static func linkedVersion(in output: String, library: String) -> [Int]? {
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        for prefix in ["Linked with \(library) ", "Compiled with \(library) "] {
            guard let line = lines.first(where: { $0.hasPrefix(prefix) }) else { continue }
            let numbers = line.dropFirst(prefix.count).split(separator: ".").prefix(3).map { part in
                Int(part.prefix(while: \.isNumber))
            }
            guard numbers.count >= 2, !numbers.contains(where: { $0 == nil }) else { return nil }
            return numbers.compactMap { $0 } + Array(repeating: 0, count: 3 - numbers.count)
        }
        return nil
    }
}
