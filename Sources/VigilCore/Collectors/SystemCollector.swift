import Darwin
import Foundation
import IOKit

public final class SystemCollector: @unchecked Sendable {
    private struct CoreTicks {
        let user: UInt32
        let system: UInt32
        let idle: UInt32
        let nice: UInt32
    }

    private struct DiskTotals {
        let timestamp: TimeInterval
        let readBytes: UInt64
        let writeBytes: UInt64
        let readOps: UInt64
        let writeOps: UInt64
    }

    private struct NetInterfaceTotals {
        let bytesIn: UInt64
        let bytesOut: UInt64
    }

    private let lock = NSLock()
    private var previousCoreTicks: [CoreTicks] = []
    private var previousDiskTotals: DiskTotals?
    private var previousNetTimestamp: TimeInterval?
    private var previousNetTotals: [String: NetInterfaceTotals] = [:]
    private var cachedVolumes: [DiskVolumeInfo] = []
    private var lastVolumeRefresh: TimeInterval = 0

    public let hardwareInfo: HostHardwareInfo

    public init() {
        self.hardwareInfo = Self.readHardwareInfo()
    }

    public func collect(processCount: Int = 0, threadCount: Int = 0) -> SystemMetricsSnapshot {
        lock.lock()
        defer { lock.unlock() }

        let nowDate = Date()
        let now = nowDate.timeIntervalSince1970

        let (totalCPU, userCPU, sysCPU, cores) = collectCPU()
        let memory = collectMemory()
        let disk = collectDisk(now: now)
        let network = collectNetwork(now: now)
        let loadAvg = readLoadAverage()
        let uptime = readUptime(now: now)

        return SystemMetricsSnapshot(
            timestamp: nowDate,
            cpuTotalPercent: totalCPU,
            cpuUserPercent: userCPU,
            cpuSystemPercent: sysCPU,
            perCoreUsage: cores,
            loadAverage: loadAvg,
            uptimeSeconds: uptime,
            processCount: processCount,
            threadCount: threadCount,
            memory: memory,
            disk: disk,
            network: network
        )
    }

    // MARK: - Hardware Info

    private static func readHardwareInfo() -> HostHardwareInfo {
        let brand = sysctlString("machdep.cpu.brand_string") ?? "Apple Silicon"
        let logical = Int(sysctlInt32("hw.ncpu") ?? Int32(ProcessInfo.processInfo.processorCount))
        let pCores = Int(sysctlInt32("hw.perflevel0.logicalcpu") ?? 0)
        let eCores = Int(sysctlInt32("hw.perflevel1.logicalcpu") ?? 0)
        let memSize = sysctlUInt64("hw.memsize") ?? ProcessInfo.processInfo.physicalMemory
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString

        return HostHardwareInfo(
            cpuBrand: brand,
            logicalCoreCount: logical,
            performanceCoreCount: pCores,
            efficiencyCoreCount: eCores,
            physicalMemoryBytes: memSize,
            osVersionString: osVersion
        )
    }

    // MARK: - CPU

    private func collectCPU() -> (total: Double, user: Double, system: Double, cores: [CoreUsage]) {
        var numCPUs: natural_t = 0
        var cpuInfoPtr: processor_info_array_t?
        var numCpuInfo: mach_msg_type_number_t = 0

        let kr = host_processor_info(
            mach_host_self(),
            PROCESSOR_CPU_LOAD_INFO,
            &numCPUs,
            &cpuInfoPtr,
            &numCpuInfo
        )
        guard kr == KERN_SUCCESS, let cpuInfo = cpuInfoPtr else {
            return (0, 0, 0, [])
        }
        defer {
            let byteCount = vm_size_t(numCpuInfo) * vm_size_t(MemoryLayout<integer_t>.size)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: cpuInfo), byteCount)
        }

        let coreCount = Int(numCPUs)
        var currentTicks: [CoreTicks] = []
        currentTicks.reserveCapacity(coreCount)

        for i in 0..<coreCount {
            let base = i * Int(CPU_STATE_MAX)
            let user = UInt32(bitPattern: cpuInfo[base + Int(CPU_STATE_USER)])
            let system = UInt32(bitPattern: cpuInfo[base + Int(CPU_STATE_SYSTEM)])
            let idle = UInt32(bitPattern: cpuInfo[base + Int(CPU_STATE_IDLE)])
            let nice = UInt32(bitPattern: cpuInfo[base + Int(CPU_STATE_NICE)])
            currentTicks.append(CoreTicks(user: user, system: system, idle: idle, nice: nice))
        }

        defer {
            previousCoreTicks = currentTicks
        }

        let hasHybridClusters = hardwareInfo.performanceCoreCount > 0 && hardwareInfo.efficiencyCoreCount > 0
        let eCoreCount = hardwareInfo.efficiencyCoreCount

        guard previousCoreTicks.count == coreCount else {
            let emptyCores = (0..<coreCount).map { idx in
                let kind: CoreClusterKind = hasHybridClusters ? (idx < eCoreCount ? .efficiency : .performance) : .standard
                return CoreUsage(index: idx, cluster: kind, userPercent: 0, systemPercent: 0, nicePercent: 0)
            }
            return (0, 0, 0, emptyCores)
        }

        var cores: [CoreUsage] = []
        cores.reserveCapacity(coreCount)

        var sumUser = 0.0
        var sumSystem = 0.0
        var sumTotal = 0.0

        for i in 0..<coreCount {
            let cur = currentTicks[i]
            let prev = previousCoreTicks[i]

            let dUser = Double(cur.user &- prev.user)
            let dSys = Double(cur.system &- prev.system)
            let dIdle = Double(cur.idle &- prev.idle)
            let dNice = Double(cur.nice &- prev.nice)
            let dTotal = dUser + dSys + dIdle + dNice

            let userPct = dTotal > 0 ? (dUser / dTotal) * 100.0 : 0.0
            let sysPct = dTotal > 0 ? (dSys / dTotal) * 100.0 : 0.0
            let nicePct = dTotal > 0 ? (dNice / dTotal) * 100.0 : 0.0

            let kind: CoreClusterKind = hasHybridClusters ? (i < eCoreCount ? .efficiency : .performance) : .standard
            let usage = CoreUsage(index: i, cluster: kind, userPercent: userPct, systemPercent: sysPct, nicePercent: nicePct)
            cores.append(usage)

            sumUser += userPct + nicePct
            sumSystem += sysPct
            sumTotal += usage.totalPercent
        }

        let divisor = max(1.0, Double(coreCount))
        return (
            total: min(100.0, sumTotal / divisor),
            user: min(100.0, sumUser / divisor),
            system: min(100.0, sumSystem / divisor),
            cores: cores
        )
    }

    // MARK: - Memory

    private func collectMemory() -> MemoryMetrics {
        let totalMem = hardwareInfo.physicalMemoryBytes
        var vmStats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)

        let kr = withUnsafeMutablePointer(to: &vmStats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, intPtr, &count)
            }
        }

        guard kr == KERN_SUCCESS else {
            return .empty
        }

        var rawPageSize: vm_size_t = 0
        let pageSize: UInt64 = host_page_size(mach_host_self(), &rawPageSize) == KERN_SUCCESS && rawPageSize > 0
            ? UInt64(rawPageSize)
            : UInt64(max(4096, sysconf(_SC_PAGESIZE)))
        let activeBytes = UInt64(vmStats.active_count) &* pageSize
        let wiredBytes = UInt64(vmStats.wire_count) &* pageSize
        let compressedBytes = UInt64(vmStats.compressor_page_count) &* pageSize
        let externalPages = UInt64(vmStats.external_page_count)
        let purgeablePages = UInt64(vmStats.purgeable_count)
        let internalPages = UInt64(vmStats.internal_page_count)

        let cachedFilesBytes = (externalPages &+ purgeablePages) &* pageSize
        let appPages = internalPages > purgeablePages ? (internalPages - purgeablePages) : 0
        let appMemoryBytes = appPages &* pageSize
        let usedBytes = min(totalMem, appMemoryBytes &+ wiredBytes &+ compressedBytes)
        let freeBytes = totalMem > usedBytes ? totalMem - usedBytes : 0

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        let swapTotal: UInt64
        let swapUsed: UInt64
        if sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0 {
            swapTotal = swap.xsu_total
            swapUsed = swap.xsu_used
        } else {
            swapTotal = 0
            swapUsed = 0
        }

        let pressureRaw = Int(Self.sysctlInt32("kern.memorystatus_vm_pressure_level") ?? 1)
        let pressure = MemoryPressureLevel(rawValue: pressureRaw) ?? .normal

        return MemoryMetrics(
            totalBytes: totalMem,
            usedBytes: usedBytes,
            activeBytes: activeBytes,
            wiredBytes: wiredBytes,
            compressedBytes: compressedBytes,
            cachedFilesBytes: cachedFilesBytes,
            freeBytes: freeBytes,
            swapTotalBytes: swapTotal,
            swapUsedBytes: swapUsed,
            pressureLevel: pressure
        )
    }

    // MARK: - Disk (IOKit IOBlockStorageDriver)

    private func collectDisk(now: TimeInterval) -> DiskMetrics {
        var totalReadBytes: UInt64 = 0
        var totalWriteBytes: UInt64 = 0
        var totalReadOps: UInt64 = 0
        var totalWriteOps: UInt64 = 0

        if let matching = IOServiceMatching("IOBlockStorageDriver") {
            var iterator: io_iterator_t = 0
            let kr = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator)
            if kr == KERN_SUCCESS {
                defer { IOObjectRelease(iterator) }
                var service = IOIteratorNext(iterator)
                while service != 0 {
                    defer {
                        IOObjectRelease(service)
                        service = IOIteratorNext(iterator)
                    }
                    var propsRef: Unmanaged<CFMutableDictionary>?
                    let propKr = IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0)
                    guard propKr == KERN_SUCCESS, let props = propsRef?.takeRetainedValue() as? [String: Any] else {
                        continue
                    }
                    if let stats = props["Statistics"] as? [String: Any] {
                        if let br = stats["Bytes (Read)"] as? NSNumber { totalReadBytes &+= br.uint64Value }
                        if let bw = stats["Bytes (Write)"] as? NSNumber { totalWriteBytes &+= bw.uint64Value }
                        if let or = stats["Operations (Read)"] as? NSNumber { totalReadOps &+= or.uint64Value }
                        if let ow = stats["Operations (Write)"] as? NSNumber { totalWriteOps &+= ow.uint64Value }
                    }
                }
            }
        }

        var readRate = 0.0
        var writeRate = 0.0
        var readOpsRate = 0.0
        var writeOpsRate = 0.0

        if let prev = previousDiskTotals {
            let dt = now - prev.timestamp
            if dt > 0.05 {
                if totalReadBytes >= prev.readBytes {
                    readRate = Double(totalReadBytes - prev.readBytes) / dt
                }
                if totalWriteBytes >= prev.writeBytes {
                    writeRate = Double(totalWriteBytes - prev.writeBytes) / dt
                }
                if totalReadOps >= prev.readOps {
                    readOpsRate = Double(totalReadOps - prev.readOps) / dt
                }
                if totalWriteOps >= prev.writeOps {
                    writeOpsRate = Double(totalWriteOps - prev.writeOps) / dt
                }
            }
        }

        previousDiskTotals = DiskTotals(
            timestamp: now,
            readBytes: totalReadBytes,
            writeBytes: totalWriteBytes,
            readOps: totalReadOps,
            writeOps: totalWriteOps
        )

        // Refresh mounted volume list every 15 seconds.
        if now - lastVolumeRefresh >= 15 || cachedVolumes.isEmpty {
            cachedVolumes = collectVolumes()
            lastVolumeRefresh = now
        }

        return DiskMetrics(
            readBytesPerSec: readRate,
            writeBytesPerSec: writeRate,
            readOpsPerSec: readOpsRate,
            writeOpsPerSec: writeOpsRate,
            totalBytesRead: totalReadBytes,
            totalBytesWritten: totalWriteBytes,
            volumes: cachedVolumes
        )
    }

    private func collectVolumes() -> [DiskVolumeInfo] {
        let keys: [URLResourceKey] = [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ]
        guard let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys,
            options: [.skipHiddenVolumes]
        ) else {
            return []
        }

        var volumes: [DiskVolumeInfo] = []
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  let total = values.volumeTotalCapacity, total > 0 else {
                continue
            }
            let avail: Int64
            if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
                avail = important
            } else {
                avail = Int64(values.volumeAvailableCapacity ?? 0)
            }
            let name = values.volumeName ?? url.lastPathComponent
            volumes.append(
                DiskVolumeInfo(
                    mountPath: url.path,
                    name: name.isEmpty ? "Macintosh HD" : name,
                    totalBytes: UInt64(total),
                    availableBytes: UInt64(max(0, avail))
                )
            )
        }
        return volumes
    }

    // MARK: - Network (getifaddrs AF_LINK)

    private func collectNetwork(now: TimeInterval) -> NetworkMetrics {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let firstAddr = ifaddrPtr else {
            return .empty
        }
        defer { freeifaddrs(firstAddr) }

        var currentMap: [String: (inBytes: UInt64, outBytes: UInt64, isUp: Bool)] = [:]
        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr

        while let ptr = cursor {
            defer { cursor = ptr.pointee.ifa_next }
            guard let addr = ptr.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK) else {
                continue
            }
            let name = String(cString: ptr.pointee.ifa_name)
            // Skip loopback and virtual tunnel duplicates to avoid double-counting traffic.
            if name.hasPrefix("lo") || name.hasPrefix("utun") || name.hasPrefix("awdl") || name.hasPrefix("llw") || name.hasPrefix("anpi") {
                continue
            }
            let flags = Int32(ptr.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0

            guard let dataPtr = ptr.pointee.ifa_data else { continue }
            let ifData = dataPtr.assumingMemoryBound(to: if_data.self).pointee
            let inBytes = UInt64(ifData.ifi_ibytes)
            let outBytes = UInt64(ifData.ifi_obytes)

            if let existing = currentMap[name] {
                currentMap[name] = (
                    inBytes: max(existing.inBytes, inBytes),
                    outBytes: max(existing.outBytes, outBytes),
                    isUp: existing.isUp || isUp
                )
            } else {
                currentMap[name] = (inBytes, outBytes, isUp)
            }
        }

        let dt = previousNetTimestamp.map { now - $0 } ?? 0
        var totalInRate = 0.0
        var totalOutRate = 0.0
        var totalInBytes: UInt64 = 0
        var totalOutBytes: UInt64 = 0
        var interfaces: [NetworkInterfaceMetrics] = []

        for (name, cur) in currentMap.sorted(by: { $0.key < $1.key }) {
            var inRate = 0.0
            var outRate = 0.0
            if dt > 0.05, let prev = previousNetTotals[name] {
                if cur.inBytes >= prev.bytesIn {
                    inRate = Double(cur.inBytes - prev.bytesIn) / dt
                }
                if cur.outBytes >= prev.bytesOut {
                    outRate = Double(cur.outBytes - prev.bytesOut) / dt
                }
            }
            if cur.isUp || cur.inBytes > 0 || cur.outBytes > 0 {
                interfaces.append(
                    NetworkInterfaceMetrics(
                        name: name,
                        bytesInPerSec: inRate,
                        bytesOutPerSec: outRate,
                        totalBytesIn: cur.inBytes,
                        totalBytesOut: cur.outBytes,
                        isUp: cur.isUp
                    )
                )
                totalInRate += inRate
                totalOutRate += outRate
                totalInBytes &+= cur.inBytes
                totalOutBytes &+= cur.outBytes
            }
        }

        previousNetTimestamp = now
        previousNetTotals = currentMap.mapValues { NetInterfaceTotals(bytesIn: $0.inBytes, bytesOut: $0.outBytes) }

        return NetworkMetrics(
            bytesInPerSec: totalInRate,
            bytesOutPerSec: totalOutRate,
            totalBytesIn: totalInBytes,
            totalBytesOut: totalOutBytes,
            interfaces: interfaces
        )
    }

    // MARK: - Misc sysctl helpers

    private func readLoadAverage() -> [Double] {
        var loads = [Double](repeating: 0, count: 3)
        if getloadavg(&loads, 3) == 3 {
            return loads
        }
        return [0, 0, 0]
    }

    private func readUptime(now: TimeInterval) -> TimeInterval {
        var bootTime = timeval()
        var size = MemoryLayout<timeval>.size
        if sysctlbyname("kern.boottime", &bootTime, &size, nil, 0) == 0 {
            let bootSec = Double(bootTime.tv_sec) + Double(bootTime.tv_usec) / 1_000_000.0
            return max(0, now - bootSec)
        }
        return ProcessInfo.processInfo.systemUptime
    }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        let bytes = buf.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func sysctlInt32(_ name: String) -> Int32? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return value
    }

    private static func sysctlUInt64(_ name: String) -> UInt64? {
        var value: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return value
    }
}
