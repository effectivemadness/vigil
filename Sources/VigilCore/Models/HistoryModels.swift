import Foundation

public enum TimeRangePreset: String, CaseIterable, Identifiable, Sendable {
    case last15Minutes = "15분"
    case last1Hour = "1시간"
    case last6Hours = "6시간"
    case last24Hours = "24시간"
    case last3Days = "3일"
    case last7Days = "7일"
    case last30Days = "30일"

    public var id: String { rawValue }

    public var durationSeconds: TimeInterval {
        switch self {
        case .last15Minutes: return 15 * 60
        case .last1Hour: return 60 * 60
        case .last6Hours: return 6 * 60 * 60
        case .last24Hours: return 24 * 60 * 60
        case .last3Days: return 3 * 24 * 60 * 60
        case .last7Days: return 7 * 24 * 60 * 60
        case .last30Days: return 30 * 24 * 60 * 60
        }
    }

    /// Default click window radius when clicking a single point on the timeline chart.
    public var defaultClickWindowSeconds: TimeInterval {
        switch self {
        case .last15Minutes: return 15
        case .last1Hour: return 45
        case .last6Hours: return 180
        case .last24Hours: return 600
        case .last3Days: return 1800
        case .last7Days: return 3600
        case .last30Days: return 10800
        }
    }
}

public enum HistoryMetric: String, CaseIterable, Identifiable, Sendable {
    case cpu = "CPU"
    case memory = "메모리"
    case diskIO = "디스크 I/O"
    case network = "네트워크"

    public var id: String { rawValue }
}

public enum HistoryTopSort: String, CaseIterable, Identifiable, Sendable {
    case cpuAvg = "평균 CPU"
    case cpuPeak = "최대 CPU"
    case memoryPeak = "최대 메모리"
    case diskTotalBytes = "총 디스크 I/O"
    case diskWriteBytes = "디스크 쓰기"
    case diskReadBytes = "디스크 읽기"

    public var id: String { rawValue }
}

public struct SystemHistoryPoint: Identifiable, Hashable, Sendable, Codable {
    public let timestamp: Date
    public let cpuTotalPercent: Double
    public let cpuUserPercent: Double
    public let cpuSystemPercent: Double
    public let memoryUsedBytes: UInt64
    public let memoryUsedPercent: Double
    public let memoryPressure: Int
    public let swapUsedBytes: UInt64
    public let diskReadBytesPerSec: Double
    public let diskWriteBytesPerSec: Double
    public let netInBytesPerSec: Double
    public let netOutBytesPerSec: Double

    public var id: TimeInterval { timestamp.timeIntervalSince1970 }
    public var diskTotalBytesPerSec: Double { diskReadBytesPerSec + diskWriteBytesPerSec }
    public var netTotalBytesPerSec: Double { netInBytesPerSec + netOutBytesPerSec }

    public init(
        timestamp: Date,
        cpuTotalPercent: Double,
        cpuUserPercent: Double,
        cpuSystemPercent: Double,
        memoryUsedBytes: UInt64,
        memoryUsedPercent: Double,
        memoryPressure: Int,
        swapUsedBytes: UInt64,
        diskReadBytesPerSec: Double,
        diskWriteBytesPerSec: Double,
        netInBytesPerSec: Double,
        netOutBytesPerSec: Double
    ) {
        self.timestamp = timestamp
        self.cpuTotalPercent = cpuTotalPercent
        self.cpuUserPercent = cpuUserPercent
        self.cpuSystemPercent = cpuSystemPercent
        self.memoryUsedBytes = memoryUsedBytes
        self.memoryUsedPercent = memoryUsedPercent
        self.memoryPressure = memoryPressure
        self.swapUsedBytes = swapUsedBytes
        self.diskReadBytesPerSec = diskReadBytesPerSec
        self.diskWriteBytesPerSec = diskWriteBytesPerSec
        self.netInBytesPerSec = netInBytesPerSec
        self.netOutBytesPerSec = netOutBytesPerSec
    }
}

public struct IntervalProcessSummary: Identifiable, Hashable, Sendable, Codable {
    public let processKey: String
    public let name: String
    public let bundleIdentifier: String?
    public let executablePath: String
    public let sampleCount: Int
    public let distinctPIDCount: Int
    public let latestPID: Int32
    public let avgCPUPercent: Double
    public let peakCPUPercent: Double
    public let avgMemoryBytes: UInt64
    public let peakMemoryBytes: UInt64
    public let avgDiskReadBytesPerSec: Double
    public let avgDiskWriteBytesPerSec: Double
    public let peakDiskBytesPerSec: Double
    /// Estimated total bytes read in this interval (rate * sample interval summed).
    public let estimatedDiskReadBytes: UInt64
    /// Estimated total bytes written in this interval (rate * sample interval summed).
    public let estimatedDiskWriteBytes: UInt64
    public let peakTimestamp: Date

    public var id: String { processKey }
    public var estimatedDiskTotalBytes: UInt64 { estimatedDiskReadBytes &+ estimatedDiskWriteBytes }

    public init(
        processKey: String,
        name: String,
        bundleIdentifier: String?,
        executablePath: String,
        sampleCount: Int,
        distinctPIDCount: Int,
        latestPID: Int32,
        avgCPUPercent: Double,
        peakCPUPercent: Double,
        avgMemoryBytes: UInt64,
        peakMemoryBytes: UInt64,
        avgDiskReadBytesPerSec: Double,
        avgDiskWriteBytesPerSec: Double,
        peakDiskBytesPerSec: Double,
        estimatedDiskReadBytes: UInt64,
        estimatedDiskWriteBytes: UInt64,
        peakTimestamp: Date
    ) {
        self.processKey = processKey
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.executablePath = executablePath
        self.sampleCount = sampleCount
        self.distinctPIDCount = distinctPIDCount
        self.latestPID = latestPID
        self.avgCPUPercent = avgCPUPercent
        self.peakCPUPercent = peakCPUPercent
        self.avgMemoryBytes = avgMemoryBytes
        self.peakMemoryBytes = peakMemoryBytes
        self.avgDiskReadBytesPerSec = avgDiskReadBytesPerSec
        self.avgDiskWriteBytesPerSec = avgDiskWriteBytesPerSec
        self.peakDiskBytesPerSec = peakDiskBytesPerSec
        self.estimatedDiskReadBytes = estimatedDiskReadBytes
        self.estimatedDiskWriteBytes = estimatedDiskWriteBytes
        self.peakTimestamp = peakTimestamp
    }
}

public struct ProcessTimelinePoint: Identifiable, Hashable, Sendable, Codable {
    public let timestamp: Date
    public let cpuPercent: Double
    public let peakCPUPercent: Double
    public let memoryBytes: UInt64
    public let diskReadBytesPerSec: Double
    public let diskWriteBytesPerSec: Double
    public let threadCount: Int32
    public let instanceCount: Int

    public var id: TimeInterval { timestamp.timeIntervalSince1970 }
    public var diskTotalBytesPerSec: Double { diskReadBytesPerSec + diskWriteBytesPerSec }

    public init(
        timestamp: Date,
        cpuPercent: Double,
        peakCPUPercent: Double,
        memoryBytes: UInt64,
        diskReadBytesPerSec: Double,
        diskWriteBytesPerSec: Double,
        threadCount: Int32,
        instanceCount: Int
    ) {
        self.timestamp = timestamp
        self.cpuPercent = cpuPercent
        self.peakCPUPercent = peakCPUPercent
        self.memoryBytes = memoryBytes
        self.diskReadBytesPerSec = diskReadBytesPerSec
        self.diskWriteBytesPerSec = diskWriteBytesPerSec
        self.threadCount = threadCount
        self.instanceCount = instanceCount
    }
}

public struct RecordedProcessDescriptor: Identifiable, Hashable, Sendable, Codable {
    public let processKey: String
    public let name: String
    public let bundleIdentifier: String?
    public let executablePath: String
    public let sampleCount: Int
    public let peakCPUPercent: Double
    public let peakMemoryBytes: UInt64
    public let peakDiskBytesPerSec: Double

    public var id: String { processKey }

    public init(
        processKey: String,
        name: String,
        bundleIdentifier: String?,
        executablePath: String,
        sampleCount: Int,
        peakCPUPercent: Double,
        peakMemoryBytes: UInt64,
        peakDiskBytesPerSec: Double
    ) {
        self.processKey = processKey
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.executablePath = executablePath
        self.sampleCount = sampleCount
        self.peakCPUPercent = peakCPUPercent
        self.peakMemoryBytes = peakMemoryBytes
        self.peakDiskBytesPerSec = peakDiskBytesPerSec
    }
}

public struct HistoryDatabaseStats: Hashable, Sendable, Codable {
    public let databasePath: String
    public let fileSizeBytes: UInt64
    public let systemSampleCount: Int
    public let processSampleCount: Int
    public let oldestTimestamp: Date?
    public let newestTimestamp: Date?

    public init(
        databasePath: String,
        fileSizeBytes: UInt64,
        systemSampleCount: Int,
        processSampleCount: Int,
        oldestTimestamp: Date?,
        newestTimestamp: Date?
    ) {
        self.databasePath = databasePath
        self.fileSizeBytes = fileSizeBytes
        self.systemSampleCount = systemSampleCount
        self.processSampleCount = processSampleCount
        self.oldestTimestamp = oldestTimestamp
        self.newestTimestamp = newestTimestamp
    }

    public static let empty = HistoryDatabaseStats(
        databasePath: "",
        fileSizeBytes: 0,
        systemSampleCount: 0,
        processSampleCount: 0,
        oldestTimestamp: nil,
        newestTimestamp: nil
    )
}
