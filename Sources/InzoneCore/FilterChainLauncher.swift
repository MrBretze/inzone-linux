import Foundation
import Glibc

package enum FilterChainLauncher {
    // Linux exposes the hybrid PMUs as CPU lists. PipeWire consumes a JSON array of individual CPU IDs.
    private static func cpuList(_ text: String) -> Set<Int>? {
        let fields = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ",", omittingEmptySubsequences: false)
        var cpus = Set<Int>()
        for field in fields {
            let ends = field.split(separator: "-", omittingEmptySubsequences: false)
            guard (1...2).contains(ends.count),
                  ends.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
                  let first = Int(ends[0]), let last = Int(ends[ends.count - 1]),
                  first <= last, last < MemoryLayout<cpu_set_t>.size * 8 else { return nil }
            cpus.formUnion(first...last)
        }
        return cpus.isEmpty ? nil : cpus
    }

    private static func field(_ key: String, in text: String) -> String? {
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: ":", maxSplits: 1)
            if fields.count == 2 && fields[0].trimmingCharacters(in: .whitespaces) == key {
                return fields[1].trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    static func arguments(read: (String) throws -> String) -> [String] {
        let defaults = ["-c", "filter-chain.conf"]
        // Never infer core types from numbering, frequency, model names or SMT.
        guard let info = try? read("/proc/cpuinfo"),
              field("vendor_id", in: info) == "GenuineIntel",
              let core = try? read("/sys/bus/event_source/devices/cpu_core/cpus"),
              let atom = try? read("/sys/bus/event_source/devices/cpu_atom/cpus"),
              let performance = cpuList(core), let efficiency = cpuList(atom),
              performance.isDisjoint(with: efficiency),
              let onlineList = try? read("/sys/devices/system/cpu/online"),
              let online = cpuList(onlineList), !efficiency.isDisjoint(with: online),
              let status = try? read("/proc/thread-self/status"),
              let mask = field("Cpus_allowed_list", in: status),
              let allowed = cpuList(mask) else { return defaults }
        let selected = performance.intersection(online).intersection(allowed)
        guard !selected.isEmpty else { return defaults }
        let list = selected.sorted().map(String.init).joined(separator: ",")
        return defaults + ["-P", "{ thread.affinity = [ \(list) ] }"]
    }

    package static func run(paths: InzonePaths) throws -> Never {
        let executable = "/usr/bin/pipewire"
        let options = arguments { try String(contentsOfFile: $0, encoding: .utf8) }
        guard setenv("PIPEWIRE_CONFIG_DIR", paths.configDirectory.path, 1) == 0 else {
            throw InzoneError.message("Cannot select the INZONE filter configuration.")
        }
        // Replace the launcher so systemd tracks PipeWire itself, including restarts and stop signals.
        var argv = ([executable] + options).map { strdup($0) }
        defer { for arg in argv { free(arg) } }
        guard !argv.contains(where: { $0 == nil }) else {
            throw InzoneError.message("Cannot allocate PipeWire arguments.")
        }
        argv.append(nil)
        execv(executable, &argv)
        throw InzoneError.message("Cannot start the INZONE filter chain: \(String(cString: strerror(errno)))")
    }
}
