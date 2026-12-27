import Darwin
import Foundation

/// Opt-in memory diagnostics (`JACKET_MEMLOG=1`). Writes a compact line per
/// event so a real playback session can be audited without Instruments.
public enum MemoryDiagnostics {
    public static var isEnabled: Bool {
        ProcessInfo.processInfo.environment["JACKET_MEMLOG"] == "1"
    }

    public static var stressEnabled: Bool {
        ProcessInfo.processInfo.environment["JACKET_STRESS"] == "1"
    }

    public static func residentMegabytes() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(
            MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) { pointer -> kern_return_t in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), rebound, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Double(info.resident_size) / 1024 / 1024
    }

    public static var logURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base
            .appendingPathComponent(JacketAppVariant.applicationSupportName, isDirectory: true)
            .appendingPathComponent("memory.log")
    }

    public static func log(_ message: String) {
        guard isEnabled else { return }
        let line = String(format: "[%.1f MB] %@\n", residentMegabytes(), message)
        guard let data = line.data(using: .utf8) else { return }
        let url = logURL
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            if (try? handle.seekToEnd()) != nil {
                // Keep the diagnostic file bounded.
                if handle.offsetInFile > 512 * 1024 {
                    try? handle.truncate(atOffset: 0)
                }
                try? handle.write(contentsOf: data)
            }
        } else {
            try? data.write(to: url)
        }
    }
}
