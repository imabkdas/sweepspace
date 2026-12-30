import Darwin
import Foundation
import IOKit
import IOKit.ps

/// Memory in use, counted as Activity Monitor does.
public struct MemoryReading: Sendable, Equatable {
    public enum Pressure: Sendable { case normal, warning, critical }
    public let total: UInt64
    public let used: UInt64
    public let compressed: UInt64
    public let swapUsed: UInt64
    public let pressure: Pressure
}

public struct BatteryReading: Sendable, Equatable {
    /// Capacity compared with a new battery, in percent.
    public let health: Int
    public let cycles: Int
}

/// Processor time since the Mac started. The difference between two of them gives the load.
public struct ProcessorTicks: Sendable, Equatable {
    public let busy: UInt64
    public let total: UInt64
    
    /// The load since `earlier`, from 0 to 1.
    public func load(since earlier: ProcessorTicks) -> Double {
        guard total > earlier.total, busy >= earlier.busy else { return 0 }
        return Double(busy - earlier.busy) / Double(total - earlier.total)
    }
}

/// Reads system figures without extra rights. Each call is one reading; nothing runs in between (F17).
public enum SystemMonitor {
    public static func memory() -> MemoryReading? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        
        let page = UInt64(getpagesize())
        let apps = UInt64(stats.internal_page_count) - min(UInt64(stats.internal_page_count), UInt64(stats.purgeable_count))
        let compressed = UInt64(stats.compressor_page_count) * page
        let used = (apps + UInt64(stats.wire_count)) * page + compressed
        
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        let hasSwap = sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0
        var level: Int32 = 1
        size = MemoryLayout<Int32>.size
        _ = sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0)
        
        let total = ProcessInfo.processInfo.physicalMemory
        return MemoryReading(
            total: total, used: min(used, total), compressed: compressed, swapUsed: hasSwap ? swap.xsu_used : 0,
            pressure: level >= 4 ? .critical : (level >= 2 ? .warning : .normal)
        )
    }
    
    public static func processor() -> ProcessorTicks? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let (user, system, idle, nice) = info.cpu_ticks
        let busy = UInt64(user) + UInt64(system) + UInt64(nice)
        return ProcessorTicks(busy: busy, total: busy + UInt64(idle))
    }
    
    /// Nil on a Mac without a battery.
    public static func battery() -> BatteryReading? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        func value(_ key: String) -> Any? {
            IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        }
        var properties = value("BatteryData") as? [String: Any] ?? [:]
        for key in ["DesignCapacity", "NominalChargeCapacity", "AppleRawMaxCapacity", "CycleCount"] {
            if let known = value(key) { properties[key] = known }
        }
        return battery(from: properties)
    }
    
    /// Older versions of macOS keep these at the top level, macOS 27 keeps most of them in `BatteryData`.
    static func battery(from properties: [String: Any]) -> BatteryReading? {
        guard let design = properties["DesignCapacity"] as? Int, design > 0,
              let full = (properties["NominalChargeCapacity"] ?? properties["AppleRawMaxCapacity"]) as? Int,
              let cycles = properties["CycleCount"] as? Int else { return nil }
        return BatteryReading(health: min(100, Int((Double(full) / Double(design) * 100).rounded())), cycles: cycles)
    }
    
    /// Whether the Mac runs on its battery now. False for a Mac without one.
    public static func isOnBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return source as String == kIOPSBatteryPowerValue
    }
    
    /// The memory of each given app together with the processes it started.
    public static func memory(ofApps pids: Set<Int32>) -> [Int32: UInt64] {
        let capacity = Int(proc_listallpids(nil, 0)) + 64
        var all = [Int32](repeating: 0, count: capacity)
        let found = Int(proc_listallpids(&all, Int32(capacity * MemoryLayout<Int32>.size)))
        guard found > 0 else { return [:] }
        
        var parents: [Int32: Int32] = [:]
        for pid in all.prefix(found) {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size { parents[pid] = Int32(info.pbi_ppid) }
        }
        
        var result: [Int32: UInt64] = [:]
        for pid in parents.keys {
            var current = pid
            var steps = 0
            while !pids.contains(current), let parent = parents[current], parent > 1, steps < 20 {
                current = parent
                steps += 1
            }
            guard pids.contains(current) else { continue }
            result[current, default: 0] += footprint(of: pid)
        }
        return result
    }
    
    private static func footprint(of pid: Int32) -> UInt64 {
        var usage = rusage_info_v2()
        let result = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
        }
        return result == 0 ? usage.ri_phys_footprint : 0
    }
}
