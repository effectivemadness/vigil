import Foundation

public enum ProcessViewMode: String, CaseIterable, Identifiable, Sendable {
    case apps = "앱별"
    case tree = "트리"
    case list = "목록"

    public var id: String { rawValue }
}

public enum ProcessSortField: String, CaseIterable, Identifiable, Sendable {
    case cpu = "CPU"
    case memory = "메모리"
    case diskRead = "디스크 읽기"
    case diskWrite = "디스크 쓰기"
    case diskTotal = "디스크 I/O"
    case name = "이름"
    case pid = "PID"
    case threads = "스레드"

    public var id: String { rawValue }
}

public struct ProcessSnapshot: Identifiable, Hashable, Sendable, Codable {
    public let pid: Int32
    public let ppid: Int32
    public let uid: UInt32
    public let username: String
    public let name: String
    public let executablePath: String
    public let commandLine: String
    public let bundleIdentifier: String?
    public let appName: String?

    /// CPU usage percentage (can exceed 100% on multi-core systems, matching Activity Monitor / top).
    public let cpuPercent: Double
    /// Physical memory footprint (matches Activity Monitor's Memory column when available, falls back to RSS).
    public let memoryBytes: UInt64
    /// Resident set size in bytes.
    public let residentBytes: UInt64
    /// Current disk read throughput in bytes/sec.
    public let diskReadBytesPerSec: Double
    /// Current disk write throughput in bytes/sec.
    public let diskWriteBytesPerSec: Double
    /// Cumulative disk bytes read since process start.
    public let totalDiskReadBytes: UInt64
    /// Cumulative disk bytes written since process start.
    public let totalDiskWriteBytes: UInt64
    /// Number of threads.
    public let threadCount: Int32
    /// Number of open file descriptors (when inspectable).
    public let openFileCount: Int32
    /// Process start timestamp (Unix seconds).
    public let startTime: TimeInterval
    /// Whether detailed rusage could be read (false for some root/SIP protected processes without elevated privileges).
    public let hasDetailedUsage: Bool

    public var id: Int32 { pid }

    public var diskTotalBytesPerSec: Double {
        diskReadBytesPerSec + diskWriteBytesPerSec
    }

    public var displayName: String {
        if let appName, !appName.isEmpty {
            return appName
        }
        return name
    }

    /// Stable logical key used for aggregating and querying historical trends across restarts.
    public var processKey: String {
        if let bundleIdentifier, !bundleIdentifier.isEmpty {
            return bundleIdentifier
        }
        if !executablePath.isEmpty {
            return executablePath
        }
        return name
    }

    public init(
        pid: Int32,
        ppid: Int32,
        uid: UInt32,
        username: String,
        name: String,
        executablePath: String,
        commandLine: String,
        bundleIdentifier: String?,
        appName: String?,
        cpuPercent: Double,
        memoryBytes: UInt64,
        residentBytes: UInt64,
        diskReadBytesPerSec: Double,
        diskWriteBytesPerSec: Double,
        totalDiskReadBytes: UInt64,
        totalDiskWriteBytes: UInt64,
        threadCount: Int32,
        openFileCount: Int32,
        startTime: TimeInterval,
        hasDetailedUsage: Bool
    ) {
        self.pid = pid
        self.ppid = ppid
        self.uid = uid
        self.username = username
        self.name = name
        self.executablePath = executablePath
        self.commandLine = commandLine
        self.bundleIdentifier = bundleIdentifier
        self.appName = appName
        self.cpuPercent = cpuPercent
        self.memoryBytes = memoryBytes
        self.residentBytes = residentBytes
        self.diskReadBytesPerSec = diskReadBytesPerSec
        self.diskWriteBytesPerSec = diskWriteBytesPerSec
        self.totalDiskReadBytes = totalDiskReadBytes
        self.totalDiskWriteBytes = totalDiskWriteBytes
        self.threadCount = threadCount
        self.openFileCount = openFileCount
        self.startTime = startTime
        self.hasDetailedUsage = hasDetailedUsage
    }
}

public struct ProcessGroup: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let bundleIdentifier: String?
    public let representativePath: String
    public let primaryPID: Int32
    public let processes: [ProcessSnapshot]
    public let totalCPUPercent: Double
    public let totalMemoryBytes: UInt64
    public let totalDiskReadBytesPerSec: Double
    public let totalDiskWriteBytesPerSec: Double
    public let totalThreads: Int32

    public var diskTotalBytesPerSec: Double {
        totalDiskReadBytesPerSec + totalDiskWriteBytesPerSec
    }

    public init(
        id: String,
        name: String,
        bundleIdentifier: String?,
        representativePath: String,
        primaryPID: Int32,
        processes: [ProcessSnapshot]
    ) {
        self.id = id
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.representativePath = representativePath
        self.primaryPID = primaryPID
        self.processes = processes
        self.totalCPUPercent = processes.reduce(0) { $0 + $1.cpuPercent }
        self.totalMemoryBytes = processes.reduce(0) { $0 &+ $1.memoryBytes }
        self.totalDiskReadBytesPerSec = processes.reduce(0) { $0 + $1.diskReadBytesPerSec }
        self.totalDiskWriteBytesPerSec = processes.reduce(0) { $0 + $1.diskWriteBytesPerSec }
        self.totalThreads = processes.reduce(0) { $0 + $1.threadCount }
    }
}

public struct ProcessTreeRow: Identifiable, Hashable, Sendable {
    public let process: ProcessSnapshot
    public let depth: Int
    public let hasChildren: Bool
    public let childCount: Int

    public var id: Int32 { process.pid }

    public init(process: ProcessSnapshot, depth: Int, hasChildren: Bool, childCount: Int) {
        self.process = process
        self.depth = depth
        self.hasChildren = hasChildren
        self.childCount = childCount
    }
}

public struct LiveProcessSamplePoint: Identifiable, Hashable, Sendable {
    public let timestamp: Date
    public let cpuPercent: Double
    public let memoryBytes: UInt64
    public let diskReadBytesPerSec: Double
    public let diskWriteBytesPerSec: Double

    public var id: TimeInterval { timestamp.timeIntervalSince1970 }

    public init(
        timestamp: Date,
        cpuPercent: Double,
        memoryBytes: UInt64,
        diskReadBytesPerSec: Double,
        diskWriteBytesPerSec: Double
    ) {
        self.timestamp = timestamp
        self.cpuPercent = cpuPercent
        self.memoryBytes = memoryBytes
        self.diskReadBytesPerSec = diskReadBytesPerSec
        self.diskWriteBytesPerSec = diskWriteBytesPerSec
    }
}
