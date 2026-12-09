// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Darwin

/// A point-in-time snapshot of host load, for the running-game HUD.
struct SystemStats {
    var cpuFraction: Double          // 0…1, system-wide
    var memoryUsedBytes: Double
    var memoryTotalBytes: Double
    var thermal: ProcessInfo.ThermalState

    static let empty = SystemStats(cpuFraction: 0, memoryUsedBytes: 0,
                                   memoryTotalBytes: Double(ProcessInfo.processInfo.physicalMemory),
                                   thermal: .nominal)

    var memoryFraction: Double { memoryTotalBytes > 0 ? memoryUsedBytes / memoryTotalBytes : 0 }
}

/// Reads system-wide CPU and memory via Mach host statistics. CPU is delta-based
/// (busy ticks between two samples), so keep one instance and sample it
/// repeatedly. All failures degrade gracefully to 0 rather than throwing.
@MainActor
final class SystemStatsReader {
    private var previousCPU: host_cpu_load_info?
    /// `mach_host_self()` hands out a new send right on every call and nothing
    /// released them: two calls per sample, every 1.5 s, for the whole session.
    private let host = mach_host_self()

    func sample() -> SystemStats {
        SystemStats(cpuFraction: cpuFraction(),
                    memoryUsedBytes: memoryUsedBytes(),
                    memoryTotalBytes: Double(ProcessInfo.processInfo.physicalMemory),
                    thermal: ProcessInfo.processInfo.thermalState)
    }

    private func cpuFraction() -> Double {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { ptr -> kern_return_t in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        defer { previousCPU = info }
        guard let prev = previousCPU else { return 0 }   // first sample: no delta yet
        // cpu_ticks is a fixed C array imported as a 4-tuple: user, system, idle, nice.
        let user   = Double(info.cpu_ticks.0 &- prev.cpu_ticks.0)
        let system = Double(info.cpu_ticks.1 &- prev.cpu_ticks.1)
        let idle   = Double(info.cpu_ticks.2 &- prev.cpu_ticks.2)
        let nice   = Double(info.cpu_ticks.3 &- prev.cpu_ticks.3)
        let busy = user + system + nice
        let total = busy + idle
        return total > 0 ? min(1, busy / total) : 0
    }

    private func memoryUsedBytes() -> Double {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stats) { ptr -> kern_return_t in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        let page = Double(vm_page_size)
        // Approximates macOS "Memory Used" ≈ active + wired + compressed pages.
        let usedPages = Double(stats.active_count) + Double(stats.wire_count) + Double(stats.compressor_page_count)
        return usedPages * page
    }
}
