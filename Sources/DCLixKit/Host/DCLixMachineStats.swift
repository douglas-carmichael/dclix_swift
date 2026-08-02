import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The machine facts SYSMAN, SHOW CLUSTER and MONITOR report.
///
/// The Python DCLix reads these from `psutil`. Both Swift apps already own
/// a far better, Mach/IOKit-based `HostStats` -- so rather than duplicate
/// (and diverge from) it, DCLixKit declares the shape it needs and lets
/// the host supply it. The portable default below uses only Foundation
/// plus `sysctl`/`/proc`, which is enough for headless tests and for any
/// host that doesn't override it.
public struct DCLixMachineStats: Sendable {

    public struct Volume: Sendable {
        public let device: String        // "DKA0:" or "/System/Volumes/Data"
        public let label: String
        public let totalBytes: UInt64
        public let freeBytes: UInt64

        public init(device: String, label: String, totalBytes: UInt64, freeBytes: UInt64) {
            self.device = device
            self.label = label
            self.totalBytes = totalBytes
            self.freeBytes = freeBytes
        }

        public var usedBytes: UInt64 { totalBytes > freeBytes ? totalBytes - freeBytes : 0 }
        public var percentUsed: Double {
            totalBytes == 0 ? 0 : Double(usedBytes) / Double(totalBytes) * 100
        }
    }

    public var physicalCPUs: Int
    public var logicalCPUs: Int
    public var cpuFrequencyMHz: Double
    /// 0-100 per logical CPU. Empty when the host can't sample it.
    public var perCPUPercent: [Double]
    public var memoryTotalBytes: UInt64
    public var memoryUsedBytes: UInt64
    public var memoryFreeBytes: UInt64
    public var swapTotalBytes: UInt64
    public var swapUsedBytes: UInt64
    public var bootTime: Date
    public var volumes: [Volume]
    public var processCount: Int
    public var architecture: String

    public init(physicalCPUs: Int,
                logicalCPUs: Int,
                cpuFrequencyMHz: Double,
                perCPUPercent: [Double],
                memoryTotalBytes: UInt64,
                memoryUsedBytes: UInt64,
                memoryFreeBytes: UInt64,
                swapTotalBytes: UInt64,
                swapUsedBytes: UInt64,
                bootTime: Date,
                volumes: [Volume],
                processCount: Int,
                architecture: String) {
        self.physicalCPUs = physicalCPUs
        self.logicalCPUs = logicalCPUs
        self.cpuFrequencyMHz = cpuFrequencyMHz
        self.perCPUPercent = perCPUPercent
        self.memoryTotalBytes = memoryTotalBytes
        self.memoryUsedBytes = memoryUsedBytes
        self.memoryFreeBytes = memoryFreeBytes
        self.swapTotalBytes = swapTotalBytes
        self.swapUsedBytes = swapUsedBytes
        self.bootTime = bootTime
        self.volumes = volumes
        self.processCount = processCount
        self.architecture = architecture
    }

    public var memoryPercentUsed: Double {
        memoryTotalBytes == 0 ? 0 : Double(memoryUsedBytes) / Double(memoryTotalBytes) * 100
    }

    public var swapPercentUsed: Double {
        swapTotalBytes == 0 ? 0 : Double(swapUsedBytes) / Double(swapTotalBytes) * 100
    }

    public var uptime: TimeInterval { Date().timeIntervalSince(bootTime) }

    // MARK: -- portable sampling

    /// Best-effort stats from Foundation + sysctl (macOS) or /proc (Linux).
    /// Hosts with a richer implementation override `dclixMachineStats`.
    public static func sample() -> DCLixMachineStats {
        let info = ProcessInfo.processInfo
        let logical = info.activeProcessorCount
        let physical = sysctlInt("hw.physicalcpu") ?? logical
        let frequency = Double(sysctlInt("hw.cpufrequency") ?? 0) / 1_000_000
        let total = info.physicalMemory
        let free = availableMemory() ?? total / 4
        let (swapTotal, swapUsed) = swapUsage()

        return DCLixMachineStats(
            physicalCPUs: physical,
            logicalCPUs: logical,
            cpuFrequencyMHz: frequency,
            perCPUPercent: [],
            memoryTotalBytes: total,
            memoryUsedBytes: total > free ? total - free : 0,
            memoryFreeBytes: free,
            swapTotalBytes: swapTotal,
            swapUsedBytes: swapUsed,
            bootTime: bootTime(),
            volumes: mountedVolumes(),
            processCount: 0,
            architecture: architectureName()
        )
    }

    private static func architectureName() -> String {
        #if arch(arm64)
        return "ARM64"
        #elseif arch(x86_64)
        return "X86-64"
        #else
        return "UNKNOWN"
        #endif
    }

    private static func sysctlInt(_ name: String) -> Int? {
        #if canImport(Darwin)
        var value: Int64 = 0
        var size = MemoryLayout<Int64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0, value > 0 else { return nil }
        return Int(value)
        #else
        return nil
        #endif
    }

    private static func bootTime() -> Date {
        #if canImport(Darwin)
        var boot = timeval()
        var size = MemoryLayout<timeval>.size
        if sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0, boot.tv_sec > 0 {
            return Date(timeIntervalSince1970: TimeInterval(boot.tv_sec))
        }
        #endif
        return Date().addingTimeInterval(-ProcessInfo.processInfo.systemUptime)
    }

    private static func availableMemory() -> UInt64? {
        #if canImport(Darwin)
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride
                                           / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, rebound, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        let page = UInt64(pageSize == 0 ? 4096 : pageSize)
        return (UInt64(stats.free_count) + UInt64(stats.inactive_count)) * page
        #else
        guard let text = try? String(contentsOfFile: "/proc/meminfo", encoding: .utf8) else { return nil }
        for line in text.split(separator: "\n") where line.hasPrefix("MemAvailable:") {
            let digits = line.filter { $0.isNumber }
            return (UInt64(digits) ?? 0) * 1024
        }
        return nil
        #endif
    }

    private static func swapUsage() -> (total: UInt64, used: UInt64) {
        #if canImport(Darwin)
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 {
            return (usage.xsu_total, usage.xsu_used)
        }
        #elseif canImport(Glibc)
        if let text = try? String(contentsOfFile: "/proc/meminfo", encoding: .utf8) {
            var total: UInt64 = 0, free: UInt64 = 0
            for line in text.split(separator: "\n") {
                let digits = UInt64(line.filter { $0.isNumber }) ?? 0
                if line.hasPrefix("SwapTotal:") { total = digits * 1024 }
                if line.hasPrefix("SwapFree:")  { free = digits * 1024 }
            }
            return (total, total > free ? total - free : 0)
        }
        #endif
        return (0, 0)
    }

    private static func mountedVolumes() -> [Volume] {
        let keys: [URLResourceKey] = [.volumeNameKey,
                                      .volumeTotalCapacityKey,
                                      .volumeAvailableCapacityKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys,
                                                         options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  let total = values.volumeTotalCapacity, total > 0 else { return nil }
            return Volume(device: url.path,
                          label: (values.volumeName ?? url.lastPathComponent).uppercased(),
                          totalBytes: UInt64(total),
                          freeBytes: UInt64(max(0, values.volumeAvailableCapacity ?? 0)))
        }
    }

    /// `12.4 GB` / `512 MB` -- the size rendering the reports use.
    public static func humanSize(_ bytes: UInt64) -> String {
        let gigabytes = Double(bytes) / 1_073_741_824
        if gigabytes >= 1 { return String(format: "%.2f GB", gigabytes) }
        let megabytes = Double(bytes) / 1_048_576
        return String(format: "%.0f MB", megabytes)
    }
}

public extension DCLixHost {
    /// Override in a host that already samples the machine (most do,
    /// via their `HostStats`), so SYSMAN and the DCL `SHOW MEMORY` agree.
    var dclixMachineStats: DCLixMachineStats { DCLixMachineStats.sample() }
}
