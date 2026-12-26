import Foundation

public enum CoreClusterKind: String, Sendable, Codable {
    case performance = "P"
    case efficiency = "E"
    case standard = "CPU"
}

public struct CoreUsage: Identifiable, Hashable, Sendable, Codable {
    public let index: Int
    public let cluster: CoreClusterKind
    public let userPercent: Double
    public let systemPercent: Double
    public let nicePercent: Double

    public var id: Int { index }
    public var totalPercent: Double { min(100.0, userPercent + systemPercent + nicePercent) }

    public init(index: Int, cluster: CoreClusterKind, userPercent: Double, systemPercent: Double, nicePercent: Double) {
        self.index = index
        self.cluster = cluster
        self.userPercent = userPercent
        self.systemPercent = systemPercent
        self.nicePercent = nicePercent
    }
}

public enum MemoryPressureLevel: Int, Sendable, Codable {
    case normal = 1
    case warning = 2
    case critical = 4

    public var label: String {
        switch self {
        case .normal: return "정상"
        case .warning: return "주의"
        case .critical: return "위험"
        }
    }
}

public struct MemoryMetrics: Hashable, Sendable, Codable {
    public let totalBytes: UInt64
    public let usedBytes: UInt64
    public let activeBytes: UInt64
    public let wiredBytes: UInt64
    public let compressedBytes: UInt64
    public let cachedFilesBytes: UInt64
    public let freeBytes: UInt64
    public let swapTotalBytes: UInt64
    public let swapUsedBytes: UInt64
    public let pressureLevel: MemoryPressureLevel

    public var usedPercent: Double {
        guard totalBytes > 0 else { return 0 }
        return min(100.0, (Double(usedBytes) / Double(totalBytes)) * 100.0)
    }

    public init(
        totalBytes: UInt64,
        usedBytes: UInt64,
        activeBytes: UInt64,
        wiredBytes: UInt64,
        compressedBytes: UInt64,
        cachedFilesBytes: UInt64,
        freeBytes: UInt64,
        swapTotalBytes: UInt64,
        swapUsedBytes: UInt64,
        pressureLevel: MemoryPressureLevel
    ) {
        self.totalBytes = totalBytes
        self.usedBytes = usedBytes
        self.activeBytes = activeBytes
        self.wiredBytes = wiredBytes
        self.compressedBytes = compressedBytes
        self.cachedFilesBytes = cachedFilesBytes
        self.freeBytes = freeBytes
        self.swapTotalBytes = swapTotalBytes
        self.swapUsedBytes = swapUsedBytes
        self.pressureLevel = pressureLevel
    }

    public static let empty = MemoryMetrics(
        totalBytes: 0, usedBytes: 0, activeBytes: 0, wiredBytes: 0,
        compressedBytes: 0, cachedFilesBytes: 0, freeBytes: 0,
        swapTotalBytes: 0, swapUsedBytes: 0, pressureLevel: .normal
    )
}

public struct DiskVolumeInfo: Identifiable, Hashable, Sendable, Codable {
    public let mountPath: String
    public let name: String
    public let totalBytes: UInt64
    public let availableBytes: UInt64

    public var id: String { mountPath }
    public var usedBytes: UInt64 { totalBytes >= availableBytes ? totalBytes - availableBytes : 0 }
    public var usedPercent: Double {
        guard totalBytes > 0 else { return 0 }
        return (Double(usedBytes) / Double(totalBytes)) * 100.0
    }

    public init(mountPath: String, name: String, totalBytes: UInt64, availableBytes: UInt64) {
        self.mountPath = mountPath
        self.name = name
        self.totalBytes = totalBytes
        self.availableBytes = availableBytes
    }
}

public struct DiskMetrics: Hashable, Sendable, Codable {
    public let readBytesPerSec: Double
    public let writeBytesPerSec: Double
    public let readOpsPerSec: Double
    public let writeOpsPerSec: Double
    public let totalBytesRead: UInt64
    public let totalBytesWritten: UInt64
    public let volumes: [DiskVolumeInfo]

    public var totalBytesPerSec: Double { readBytesPerSec + writeBytesPerSec }

    public init(
        readBytesPerSec: Double,
        writeBytesPerSec: Double,
        readOpsPerSec: Double,
        writeOpsPerSec: Double,
        totalBytesRead: UInt64,
        totalBytesWritten: UInt64,
        volumes: [DiskVolumeInfo]
    ) {
        self.readBytesPerSec = readBytesPerSec
        self.writeBytesPerSec = writeBytesPerSec
        self.readOpsPerSec = readOpsPerSec
        self.writeOpsPerSec = writeOpsPerSec
        self.totalBytesRead = totalBytesRead
        self.totalBytesWritten = totalBytesWritten
        self.volumes = volumes
    }

    public static let empty = DiskMetrics(
        readBytesPerSec: 0, writeBytesPerSec: 0, readOpsPerSec: 0, writeOpsPerSec: 0,
        totalBytesRead: 0, totalBytesWritten: 0, volumes: []
    )
}

public struct NetworkInterfaceMetrics: Identifiable, Hashable, Sendable, Codable {
    public let name: String
    public let bytesInPerSec: Double
    public let bytesOutPerSec: Double
    public let totalBytesIn: UInt64
    public let totalBytesOut: UInt64
    public let isUp: Bool

    public var id: String { name }

    public init(
        name: String,
        bytesInPerSec: Double,
        bytesOutPerSec: Double,
        totalBytesIn: UInt64,
        totalBytesOut: UInt64,
        isUp: Bool
    ) {
        self.name = name
        self.bytesInPerSec = bytesInPerSec
        self.bytesOutPerSec = bytesOutPerSec
        self.totalBytesIn = totalBytesIn
        self.totalBytesOut = totalBytesOut
        self.isUp = isUp
    }
}

public struct NetworkMetrics: Hashable, Sendable, Codable {
    public let bytesInPerSec: Double
    public let bytesOutPerSec: Double
    public let totalBytesIn: UInt64
    public let totalBytesOut: UInt64
    public let interfaces: [NetworkInterfaceMetrics]

    public var totalBytesPerSec: Double { bytesInPerSec + bytesOutPerSec }

    public init(
        bytesInPerSec: Double,
        bytesOutPerSec: Double,
        totalBytesIn: UInt64,
        totalBytesOut: UInt64,
        interfaces: [NetworkInterfaceMetrics]
    ) {
        self.bytesInPerSec = bytesInPerSec
        self.bytesOutPerSec = bytesOutPerSec
        self.totalBytesIn = totalBytesIn
        self.totalBytesOut = totalBytesOut
        self.interfaces = interfaces
    }

    public static let empty = NetworkMetrics(
        bytesInPerSec: 0, bytesOutPerSec: 0, totalBytesIn: 0, totalBytesOut: 0, interfaces: []
    )
}

public struct HostHardwareInfo: Hashable, Sendable, Codable {
    public let cpuBrand: String
    public let logicalCoreCount: Int
    public let performanceCoreCount: Int
    public let efficiencyCoreCount: Int
    public let physicalMemoryBytes: UInt64
    public let osVersionString: String

    public init(
        cpuBrand: String,
        logicalCoreCount: Int,
        performanceCoreCount: Int,
        efficiencyCoreCount: Int,
        physicalMemoryBytes: UInt64,
        osVersionString: String
    ) {
        self.cpuBrand = cpuBrand
        self.logicalCoreCount = logicalCoreCount
        self.performanceCoreCount = performanceCoreCount
        self.efficiencyCoreCount = efficiencyCoreCount
        self.physicalMemoryBytes = physicalMemoryBytes
        self.osVersionString = osVersionString
    }

    public static let unknown = HostHardwareInfo(
        cpuBrand: "Apple Silicon",
        logicalCoreCount: 0,
        performanceCoreCount: 0,
        efficiencyCoreCount: 0,
        physicalMemoryBytes: 0,
        osVersionString: ""
    )
}

public struct SystemMetricsSnapshot: Identifiable, Hashable, Sendable, Codable {
    public let timestamp: Date
    public let cpuTotalPercent: Double
    public let cpuUserPercent: Double
    public let cpuSystemPercent: Double
    public let perCoreUsage: [CoreUsage]
    public let loadAverage: [Double]
    public let uptimeSeconds: TimeInterval
    public let processCount: Int
    public let threadCount: Int
    public let memory: MemoryMetrics
    public let disk: DiskMetrics
    public let network: NetworkMetrics

    public var id: TimeInterval { timestamp.timeIntervalSince1970 }

    public init(
        timestamp: Date,
        cpuTotalPercent: Double,
        cpuUserPercent: Double,
        cpuSystemPercent: Double,
        perCoreUsage: [CoreUsage],
        loadAverage: [Double],
        uptimeSeconds: TimeInterval,
        processCount: Int,
        threadCount: Int,
        memory: MemoryMetrics,
        disk: DiskMetrics,
        network: NetworkMetrics
    ) {
        self.timestamp = timestamp
        self.cpuTotalPercent = cpuTotalPercent
        self.cpuUserPercent = cpuUserPercent
        self.cpuSystemPercent = cpuSystemPercent
        self.perCoreUsage = perCoreUsage
        self.loadAverage = loadAverage
        self.uptimeSeconds = uptimeSeconds
        self.processCount = processCount
        self.threadCount = threadCount
        self.memory = memory
        self.disk = disk
        self.network = network
    }

    public static let empty = SystemMetricsSnapshot(
        timestamp: Date(),
        cpuTotalPercent: 0,
        cpuUserPercent: 0,
        cpuSystemPercent: 0,
        perCoreUsage: [],
        loadAverage: [0, 0, 0],
        uptimeSeconds: 0,
        processCount: 0,
        threadCount: 0,
        memory: .empty,
        disk: .empty,
        network: .empty
    )
}
