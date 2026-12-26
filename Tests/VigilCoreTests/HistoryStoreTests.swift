import VigilCore
import Foundation
import SQLite3
import XCTest

final class HistoryStoreTests: XCTestCase {
    private func makeTempDBPath() -> String {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vigil-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.sqlite").path
    }

    private func makeProcess(
        pid: Int32,
        name: String,
        bundleID: String? = nil,
        cpu: Double,
        mem: UInt64,
        diskRead: Double = 0,
        diskWrite: Double = 0
    ) -> ProcessSnapshot {
        ProcessSnapshot(
            pid: pid,
            ppid: 1,
            uid: 501,
            username: "tester",
            name: name,
            executablePath: "/Applications/\(name).app/Contents/MacOS/\(name)",
            commandLine: "/Applications/\(name).app/Contents/MacOS/\(name)",
            bundleIdentifier: bundleID,
            appName: name,
            cpuPercent: cpu,
            memoryBytes: mem,
            residentBytes: mem,
            diskReadBytesPerSec: diskRead,
            diskWriteBytesPerSec: diskWrite,
            totalDiskReadBytes: UInt64(diskRead * 10),
            totalDiskWriteBytes: UInt64(diskWrite * 10),
            threadCount: 8,
            openFileCount: 10,
            startTime: 1_700_000_000,
            hasDetailedUsage: true
        )
    }

    private func makeSystem(timestamp: Date, cpu: Double, diskWrite: Double) -> SystemMetricsSnapshot {
        SystemMetricsSnapshot(
            timestamp: timestamp,
            cpuTotalPercent: cpu,
            cpuUserPercent: cpu * 0.7,
            cpuSystemPercent: cpu * 0.3,
            perCoreUsage: [],
            loadAverage: [1.0, 1.0, 1.0],
            uptimeSeconds: 3600,
            processCount: 120,
            threadCount: 800,
            memory: MemoryMetrics(
                totalBytes: 16 * 1024 * 1024 * 1024,
                usedBytes: 8 * 1024 * 1024 * 1024,
                activeBytes: 4 * 1024 * 1024 * 1024,
                wiredBytes: 2 * 1024 * 1024 * 1024,
                compressedBytes: 1 * 1024 * 1024 * 1024,
                cachedFilesBytes: 2 * 1024 * 1024 * 1024,
                freeBytes: 8 * 1024 * 1024 * 1024,
                swapTotalBytes: 0,
                swapUsedBytes: 0,
                pressureLevel: .normal
            ),
            disk: DiskMetrics(
                readBytesPerSec: 1_000_000,
                writeBytesPerSec: diskWrite,
                readOpsPerSec: 10,
                writeOpsPerSec: 50,
                totalBytesRead: 10_000_000,
                totalBytesWritten: 20_000_000,
                volumes: []
            ),
            network: .empty
        )
    }

    func testRecordAndQueryIntervalTopProcessesAndSingleProcessTimeline() async throws {
        let dbPath = makeTempDBPath()
        let store = try HistoryStore(path: dbPath)
        let base = Date(timeIntervalSince1970: 1_750_000_000)

        // Window A (t+0..t+4): Compiler spikes CPU; DBWriter spikes Disk Write
        for step in 0..<5 {
            let ts = base.addingTimeInterval(Double(step * 2))
            let compiler = makeProcess(pid: 101, name: "swiftc", bundleID: "com.apple.swiftc", cpu: 85.0, mem: 600_000_000, diskRead: 5_000_000, diskWrite: 500_000)
            let writer = makeProcess(pid: 202, name: "BackupDaemon", bundleID: "com.example.backup", cpu: 10.0, mem: 200_000_000, diskRead: 2_000_000, diskWrite: 40_000_000)
            try await store.recordSample(
                system: makeSystem(timestamp: ts, cpu: 65.0, diskWrite: 40_500_000),
                processes: [compiler, writer],
                sampleIntervalSeconds: 2.0
            )
        }

        // Window B (t+20..t+24): Chrome (2 PIDs sharing same bundle ID!) dominates Memory & CPU
        for step in 0..<3 {
            let ts = base.addingTimeInterval(20 + Double(step * 2))
            let chromeMain = makeProcess(pid: 301, name: "Google Chrome", bundleID: "com.google.Chrome", cpu: 30.0, mem: 1_200_000_000, diskRead: 100_000, diskWrite: 200_000)
            let chromeHelper = makeProcess(pid: 302, name: "Google Chrome Helper", bundleID: "com.google.Chrome", cpu: 45.0, mem: 900_000_000, diskRead: 50_000, diskWrite: 100_000)
            try await store.recordSample(
                system: makeSystem(timestamp: ts, cpu: 45.0, diskWrite: 300_000),
                processes: [chromeMain, chromeHelper],
                sampleIntervalSeconds: 2.0
            )
        }

        // 1. System timeline covers full range
        let sysTimeline = try await store.querySystemTimeline(from: base, to: base.addingTimeInterval(30))
        XCTAssertEqual(sysTimeline.count, 8)

        // 2. Window A top by CPU -> swiftc
        let topCPUWindowA = try await store.queryTopProcesses(
            from: base,
            to: base.addingTimeInterval(10),
            sortBy: .cpuAvg
        )
        XCTAssertEqual(topCPUWindowA.first?.processKey, "com.apple.swiftc")
        XCTAssertEqual(topCPUWindowA.first?.avgCPUPercent ?? 0, 85.0, accuracy: 0.1)

        // 3. Window A top by Disk Write -> BackupDaemon
        let topDiskWindowA = try await store.queryTopProcesses(
            from: base,
            to: base.addingTimeInterval(10),
            sortBy: .diskWriteBytes
        )
        XCTAssertEqual(topDiskWindowA.first?.processKey, "com.example.backup")
        // 5 samples * 40,000,000 B/s * 2s = 400,000,000 bytes
        XCTAssertEqual(topDiskWindowA.first?.estimatedDiskWriteBytes, 400_000_000)

        // 4. Window B sums multi-PID Chrome into a single logical entry (30+45 = 75% CPU, 2.1GB Mem)
        let topWindowB = try await store.queryTopProcesses(
            from: base.addingTimeInterval(18),
            to: base.addingTimeInterval(30),
            sortBy: .cpuAvg
        )
        let chrome = try XCTUnwrap(topWindowB.first)
        XCTAssertEqual(chrome.processKey, "com.google.Chrome")
        XCTAssertEqual(chrome.distinctPIDCount, 2)
        XCTAssertEqual(chrome.avgCPUPercent, 75.0, accuracy: 0.1)
        XCTAssertEqual(chrome.peakMemoryBytes, 2_100_000_000)

        // 5. Single-process timeline for BackupDaemon
        let writerTimeline = try await store.queryProcessTimeline(
            processKey: "com.example.backup",
            from: base,
            to: base.addingTimeInterval(30)
        )
        XCTAssertEqual(writerTimeline.count, 5)
        XCTAssertEqual(writerTimeline.first?.diskWriteBytesPerSec ?? 0, 40_000_000, accuracy: 1.0)

        // 6. Search recorded processes
        let searched = try await store.searchRecordedProcesses(
            from: base,
            to: base.addingTimeInterval(30),
            query: "backup"
        )
        XCTAssertEqual(searched.count, 1)
        XCTAssertEqual(searched.first?.processKey, "com.example.backup")

        // 7. Database stats
        let stats = try await store.databaseStats()
        XCTAssertEqual(stats.systemSampleCount, 8)
        XCTAssertGreaterThanOrEqual(stats.processSampleCount, 16)
    }

    func testMaintenancePrunesAndDownsamplesOldSamples() async throws {
        let dbPath = makeTempDBPath()
        let store = try HistoryStore(path: dbPath)
        let now = Date()

        // Expired sample (40 days ago)
        let expiredTs = now.addingTimeInterval(-40 * 86_400)
        let proc = makeProcess(pid: 50, name: "OldWorker", bundleID: "com.example.old", cpu: 20, mem: 100_000_000)
        try await store.recordSample(
            system: makeSystem(timestamp: expiredTs, cpu: 20, diskWrite: 0),
            processes: [proc],
            sampleIntervalSeconds: 2.0
        )

        // Old but within retention (36 hours ago, 3 fine-grained samples in same minute -> should roll up to 1 row!)
        let bucketBase = floor(now.addingTimeInterval(-36 * 3600).timeIntervalSince1970 / 60.0) * 60.0
        for offset in [2.0, 4.0, 6.0] {
            let ts = Date(timeIntervalSince1970: bucketBase + offset)
            try await store.recordSample(
                system: makeSystem(timestamp: ts, cpu: 30, diskWrite: 1_000_000),
                processes: [proc],
                sampleIntervalSeconds: 2.0
            )
        }

        // Fresh sample (now)
        try await store.recordSample(
            system: makeSystem(timestamp: now, cpu: 15, diskWrite: 0),
            processes: [proc],
            sampleIntervalSeconds: 2.0
        )

        try await store.performMaintenance(retentionDays: 30, downsampleOlderThanHours: 24)
        let stats = try await store.databaseStats()
        // Expired row removed; 3 old rows collapsed into 1; 1 fresh row kept -> 2 total system rows.
        XCTAssertEqual(stats.systemSampleCount, 2)
        XCTAssertEqual(stats.processSampleCount, 2)
    }

    func testBatchedEnqueueFlushesOnReadAndThreshold() async throws {
        let dbPath = makeTempDBPath()
        let store = try HistoryStore(path: dbPath, batchFlushCount: 5, batchMaxAgeSeconds: 60)
        let base = Date(timeIntervalSince1970: 1_750_010_000)

        let proc = makeProcess(pid: 77, name: "Builder", bundleID: "com.example.builder", cpu: 42.0, mem: 300_000_000, diskWrite: 8_000_000)
        for i in 0..<3 {
            try await store.enqueueSample(
                system: makeSystem(timestamp: base.addingTimeInterval(Double(i * 2)), cpu: 42.0, diskWrite: 8_000_000),
                processes: [proc],
                sampleIntervalSeconds: 2.0
            )
        }

        // Read queries automatically flush pending samples so data is immediately visible.
        let top = try await store.queryTopProcesses(from: base, to: base.addingTimeInterval(10))
        XCTAssertEqual(top.count, 1)
        XCTAssertEqual(top.first?.processKey, "com.example.builder")
        XCTAssertEqual(top.first?.sampleCount, 3)

        // Adding 5 more samples triggers automatic threshold flush.
        for i in 3..<8 {
            try await store.enqueueSample(
                system: makeSystem(timestamp: base.addingTimeInterval(Double(i * 2)), cpu: 50.0, diskWrite: 8_000_000),
                processes: [proc],
                sampleIntervalSeconds: 2.0
            )
        }
        let stats = try await store.databaseStats()
        XCTAssertEqual(stats.systemSampleCount, 8)
    }

    func testMigratesLegacyV1SchemaToNormalizedV2WithoutDataLoss() async throws {
        let dbPath = makeTempDBPath()
        var rawDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbPath, &rawDB), SQLITE_OK)
        let createLegacySQL = """
        CREATE TABLE system_samples (
            ts INTEGER NOT NULL PRIMARY KEY,
            sample_sec REAL NOT NULL,
            cpu_total REAL NOT NULL,
            cpu_user REAL NOT NULL,
            cpu_sys REAL NOT NULL,
            mem_used INTEGER NOT NULL,
            mem_pct REAL NOT NULL,
            mem_pressure INTEGER NOT NULL,
            swap_used INTEGER NOT NULL,
            disk_read_bps REAL NOT NULL,
            disk_write_bps REAL NOT NULL,
            net_in_bps REAL NOT NULL,
            net_out_bps REAL NOT NULL
        );
        CREATE TABLE process_samples (
            ts INTEGER NOT NULL,
            sample_sec REAL NOT NULL,
            pid INTEGER NOT NULL,
            process_key TEXT NOT NULL,
            name TEXT NOT NULL,
            bundle_id TEXT,
            exec_path TEXT NOT NULL,
            cpu_pct REAL NOT NULL,
            mem_bytes INTEGER NOT NULL,
            disk_read_bps REAL NOT NULL,
            disk_write_bps REAL NOT NULL,
            threads INTEGER NOT NULL
        );
        INSERT INTO system_samples VALUES (1750000000, 1.0, 25.0, 18.0, 7.0, 8000000000, 50.0, 1, 0, 1000, 2000, 0, 0);
        INSERT INTO process_samples VALUES (1750000000, 1.0, 501, 'com.legacy.app', 'LegacyApp', 'com.legacy.app', '/Applications/LegacyApp.app/Contents/MacOS/LegacyApp', 22.5, 500000000, 1000, 2000, 6);
        INSERT INTO process_samples VALUES (1750000002, 1.0, 501, 'com.legacy.app', 'LegacyApp', 'com.legacy.app', '/Applications/LegacyApp.app/Contents/MacOS/LegacyApp', 30.0, 510000000, 0, 4000, 6);
        """
        XCTAssertEqual(sqlite3_exec(rawDB, createLegacySQL, nil, nil, nil), SQLITE_OK)
        sqlite3_close(rawDB)

        // Opening with HistoryStore should migrate v1 -> v2 transparently.
        let store = try HistoryStore(path: dbPath)
        let from = Date(timeIntervalSince1970: 1_749_999_990)
        let to = Date(timeIntervalSince1970: 1_750_000_010)
        let top = try await store.queryTopProcesses(from: from, to: to)
        XCTAssertEqual(top.count, 1)
        XCTAssertEqual(top.first?.processKey, "com.legacy.app")
        XCTAssertEqual(top.first?.sampleCount, 2)
        XCTAssertEqual(top.first?.peakCPUPercent ?? 0, 30.0, accuracy: 0.01)

        let timeline = try await store.queryProcessTimeline(processKey: "com.legacy.app", from: from, to: to)
        XCTAssertEqual(timeline.count, 2)
    }
}
