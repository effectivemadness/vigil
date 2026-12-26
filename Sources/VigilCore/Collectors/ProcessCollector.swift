import Darwin
import Foundation

public final class ProcessCollector: @unchecked Sendable {
    private struct ProcessIdentity: Hashable {
        let pid: Int32
        let startTimeSec: UInt64
    }

    private struct PreviousSample {
        let timestamp: TimeInterval
        let cpuTicks: UInt64
        let diskReadBytes: UInt64
        let diskWriteBytes: UInt64
        let hasDiskIO: Bool
    }

    private struct CachedMetadata {
        let executablePath: String
        let commandLine: String
        let bundleIdentifier: String?
        let appName: String?
    }

    private struct BundleInfo {
        let identifier: String?
        let displayName: String?
    }

    private let lock = NSLock()
    private var previousSamples: [ProcessIdentity: PreviousSample] = [:]
    private var metadataCache: [ProcessIdentity: CachedMetadata] = [:]
    private var bundleCache: [String: BundleInfo] = [:]
    private var usernameCache: [UInt32: String] = [:]
    private let timebaseNumer: UInt64
    private let timebaseDenom: UInt64
    private let maxCPUPercent: Double

    public init() {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        self.timebaseNumer = info.numer == 0 ? 1 : UInt64(info.numer)
        self.timebaseDenom = info.denom == 0 ? 1 : UInt64(info.denom)
        let cores = max(1, ProcessInfo.processInfo.processorCount)
        self.maxCPUPercent = Double(cores) * 100.0
    }

    /// Collect a snapshot of all currently running processes with CPU %, physical memory footprint, and disk I/O rates.
    public func collect(includeOpenFileCounts: Bool = false) -> [ProcessSnapshot] {
        lock.lock()
        defer { lock.unlock() }

        let now = Date().timeIntervalSince1970
        let pids = listAllPIDs()
        var results: [ProcessSnapshot] = []
        results.reserveCapacity(pids.count)

        var activeIdentities = Set<ProcessIdentity>()
        activeIdentities.reserveCapacity(pids.count)

        let taskAllSize = Int32(MemoryLayout<proc_taskallinfo>.size)

        for pid in pids where pid > 0 {
            var taskAll = proc_taskallinfo()
            let ret = proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &taskAll, taskAllSize)
            if ret != taskAllSize {
                continue
            }

            let startSec = taskAll.pbsd.pbi_start_tvsec
            let startTime = Double(startSec) + Double(taskAll.pbsd.pbi_start_tvusec) / 1_000_000.0
            let identity = ProcessIdentity(pid: pid, startTimeSec: startSec)
            activeIdentities.insert(identity)

            // Fetch detailed rusage (gives physical memory footprint + exact disk read/write bytes).
            var rusage = rusage_info_v4()
            let rusageRet: Int32 = withUnsafeMutablePointer(to: &rusage) { ptr in
                ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                    proc_pid_rusage(pid, RUSAGE_INFO_V4, rebound)
                }
            }
            let hasDetailedUsage = (rusageRet == 0)

            let cpuTicks: UInt64
            let memoryBytes: UInt64
            let residentBytes: UInt64 = taskAll.ptinfo.pti_resident_size
            let totalDiskRead: UInt64
            let totalDiskWrite: UInt64

            if hasDetailedUsage {
                cpuTicks = rusage.ri_user_time &+ rusage.ri_system_time
                memoryBytes = rusage.ri_phys_footprint > 0 ? rusage.ri_phys_footprint : residentBytes
                totalDiskRead = rusage.ri_diskio_bytesread
                totalDiskWrite = rusage.ri_diskio_byteswritten
            } else {
                cpuTicks = taskAll.ptinfo.pti_total_user &+ taskAll.ptinfo.pti_total_system
                memoryBytes = residentBytes
                totalDiskRead = 0
                totalDiskWrite = 0
            }

            var cpuPercent = 0.0
            var diskReadRate = 0.0
            var diskWriteRate = 0.0

            if let prev = previousSamples[identity] {
                let dt = now - prev.timestamp
                if dt > 0.05 {
                    if cpuTicks >= prev.cpuTicks {
                        let deltaTicks = cpuTicks - prev.cpuTicks
                        let deltaNs = ticksToNanoseconds(deltaTicks)
                        let rawPercent = (Double(deltaNs) / (dt * 1_000_000_000.0)) * 100.0
                        cpuPercent = min(maxCPUPercent, max(0.0, rawPercent))
                    }
                    if hasDetailedUsage && prev.hasDiskIO {
                        if totalDiskRead >= prev.diskReadBytes {
                            diskReadRate = Double(totalDiskRead - prev.diskReadBytes) / dt
                        }
                        if totalDiskWrite >= prev.diskWriteBytes {
                            diskWriteRate = Double(totalDiskWrite - prev.diskWriteBytes) / dt
                        }
                    }
                }
            }

            previousSamples[identity] = PreviousSample(
                timestamp: now,
                cpuTicks: cpuTicks,
                diskReadBytes: totalDiskRead,
                diskWriteBytes: totalDiskWrite,
                hasDiskIO: hasDetailedUsage
            )

            let metadata = cachedMetadata(for: identity, taskAll: taskAll)
            let pbiName = extractCString(from: taskAll.pbsd.pbi_name)
            let pbiComm = extractCString(from: taskAll.pbsd.pbi_comm)
            let fallbackName: String
            if !metadata.executablePath.isEmpty {
                fallbackName = (metadata.executablePath as NSString).lastPathComponent
            } else if !pbiName.isEmpty {
                fallbackName = pbiName
            } else {
                fallbackName = pbiComm.isEmpty ? "PID \(pid)" : pbiComm
            }

            let uid = taskAll.pbsd.pbi_uid
            let username = resolveUsername(uid: uid)
            let openFiles: Int32 = includeOpenFileCounts ? countOpenFiles(pid: pid) : -1

            results.append(
                ProcessSnapshot(
                    pid: pid,
                    ppid: Int32(taskAll.pbsd.pbi_ppid),
                    uid: uid,
                    username: username,
                    name: fallbackName,
                    executablePath: metadata.executablePath,
                    commandLine: metadata.commandLine,
                    bundleIdentifier: metadata.bundleIdentifier,
                    appName: metadata.appName,
                    cpuPercent: cpuPercent,
                    memoryBytes: memoryBytes,
                    residentBytes: residentBytes,
                    diskReadBytesPerSec: diskReadRate,
                    diskWriteBytesPerSec: diskWriteRate,
                    totalDiskReadBytes: totalDiskRead,
                    totalDiskWriteBytes: totalDiskWrite,
                    threadCount: taskAll.ptinfo.pti_threadnum,
                    openFileCount: openFiles,
                    startTime: startTime,
                    hasDetailedUsage: hasDetailedUsage
                )
            )
        }

        // Prune exited processes from caches.
        if previousSamples.count > activeIdentities.count + 64 {
            previousSamples = previousSamples.filter { activeIdentities.contains($0.key) }
            metadataCache = metadataCache.filter { activeIdentities.contains($0.key) }
        }

        return results
    }

    /// Inspect the number of open file descriptors for a specific PID on demand.
    public func countOpenFiles(pid: Int32) -> Int32 {
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return -1 }
        return bytes / Int32(MemoryLayout<proc_fdinfo>.size)
    }

    /// Inspect currently open file paths (vnode descriptors) for a specific PID on demand.
    public func listOpenFilePaths(pid: Int32, limit: Int = 64) -> [String] {
        let bufferSize = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bufferSize > 0 else { return [] }

        let fdSize = MemoryLayout<proc_fdinfo>.size
        let count = Int(bufferSize) / fdSize
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: count)
        let filled = fds.withUnsafeMutableBytes { rawBuf -> Int32 in
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, rawBuf.baseAddress, Int32(rawBuf.count))
        }
        guard filled > 0 else { return [] }

        let actualCount = Int(filled) / fdSize
        var paths: [String] = []
        var seen = Set<String>()
        let vnodeInfoSize = Int32(MemoryLayout<vnode_fdinfowithpath>.size)

        for i in 0..<actualCount {
            if paths.count >= limit { break }
            let fd = fds[i]
            guard fd.proc_fdtype == PROX_FDTYPE_VNODE else { continue }
            var vnodeInfo = vnode_fdinfowithpath()
            let ret = proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &vnodeInfo, vnodeInfoSize)
            if ret == vnodeInfoSize {
                let path = extractCString(from: vnodeInfo.pvip.vip_path)
                if !path.isEmpty && seen.insert(path).inserted {
                    paths.append(path)
                }
            }
        }
        return paths
    }

    // MARK: - Private helpers

    private func listAllPIDs() -> [pid_t] {
        let estimatedBytes = proc_listallpids(nil, 0)
        guard estimatedBytes > 0 else { return [] }
        let capacity = Int(estimatedBytes) + 128
        var buffer = [pid_t](repeating: 0, count: capacity)
        let actualCount = buffer.withUnsafeMutableBufferPointer { ptr -> Int32 in
            proc_listallpids(ptr.baseAddress, Int32(ptr.count * MemoryLayout<pid_t>.size))
        }
        guard actualCount > 0 else { return [] }
        return Array(buffer.prefix(Int(actualCount)))
    }

    private func ticksToNanoseconds(_ ticks: UInt64) -> UInt64 {
        let (high, low) = ticks.multipliedFullWidth(by: timebaseNumer)
        if high == 0 {
            return low / timebaseDenom
        }
        // Fallback using Double for huge tick deltas to avoid overflow.
        let approx = (Double(ticks) * Double(timebaseNumer)) / Double(timebaseDenom)
        return UInt64(max(0, approx))
    }

    private func cachedMetadata(for identity: ProcessIdentity, taskAll: proc_taskallinfo) -> CachedMetadata {
        if let existing = metadataCache[identity] {
            return existing
        }

        let execPath = readExecutablePath(pid: identity.pid)
        let cmdLine = readCommandLine(pid: identity.pid) ?? execPath
        let bundle = resolveBundleInfo(executablePath: execPath)

        let meta = CachedMetadata(
            executablePath: execPath,
            commandLine: cmdLine,
            bundleIdentifier: bundle?.identifier,
            appName: bundle?.displayName
        )
        metadataCache[identity] = meta
        return meta
    }

    private func readExecutablePath(pid: Int32) -> String {
        // PROC_PIDPATHINFO_MAXSIZE == 4 * MAXPATHLEN (4096)
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let ret = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard ret > 0 else { return "" }
        let bytes = buffer.prefix(Int(ret)).map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private func readCommandLine(pid: Int32) -> String? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size: Int = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else {
            return nil
        }

        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else {
            return nil
        }

        let argc: Int32 = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        guard argc > 0 else { return nil }

        var index = MemoryLayout<Int32>.size
        // Skip exec_path string
        while index < size && buffer[index] != 0 { index += 1 }
        // Skip trailing NUL padding after exec_path
        while index < size && buffer[index] == 0 { index += 1 }

        var args: [String] = []
        args.reserveCapacity(min(Int(argc), 32))
        var remaining = Int(argc)

        while index < size && remaining > 0 {
            let start = index
            while index < size && buffer[index] != 0 { index += 1 }
            if index > start {
                let arg = String(decoding: buffer[start..<index], as: UTF8.self)
                args.append(arg)
            }
            remaining -= 1
            index += 1
        }

        return args.isEmpty ? nil : args.joined(separator: " ")
    }

    private func resolveBundleInfo(executablePath: String) -> BundleInfo? {
        guard !executablePath.isEmpty else { return nil }
        // Find outermost or nearest `.app/` bundle path in the executable path.
        // Prefer the outermost `.app` for helper apps inside an app bundle (e.g. Chrome Helper -> Google Chrome),
        // while keeping the helper's own bundle ID if it's a distinct helper bundle?
        // Actually grouping by outermost `.app` (e.g. `/Applications/Google Chrome.app`) groups all helpers cleanly under Chrome!
        guard let range = executablePath.range(of: ".app/") else { return nil }
        let appBundlePath = String(executablePath[..<range.upperBound].dropLast()) // ends with ".app"

        if let cached = bundleCache[appBundlePath] {
            return cached
        }

        let infoPlistPath = (appBundlePath as NSString).appendingPathComponent("Contents/Info.plist")
        var identifier: String?
        var displayName: String?

        if let dict = NSDictionary(contentsOfFile: infoPlistPath) {
            identifier = dict["CFBundleIdentifier"] as? String
            displayName = (dict["CFBundleDisplayName"] as? String)
                ?? (dict["CFBundleName"] as? String)
        }

        if displayName == nil || displayName?.isEmpty == true {
            let folderName = (appBundlePath as NSString).lastPathComponent
            displayName = folderName.hasSuffix(".app") ? String(folderName.dropLast(4)) : folderName
        }

        let info = BundleInfo(identifier: identifier, displayName: displayName)
        bundleCache[appBundlePath] = info
        return info
    }

    private func resolveUsername(uid: UInt32) -> String {
        if let cached = usernameCache[uid] {
            return cached
        }
        let name: String
        if let pw = getpwuid(uid), let cName = pw.pointee.pw_name {
            name = String(cString: cName)
        } else {
            name = String(uid)
        }
        usernameCache[uid] = name
        return name
    }

    private func extractCString<T>(from tuple: T) -> String {
        withUnsafeBytes(of: tuple) { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            let length = bytes.firstIndex(of: 0) ?? bytes.count
            return String(decoding: bytes.prefix(length), as: UTF8.self)
        }
    }
}
