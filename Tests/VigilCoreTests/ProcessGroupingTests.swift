import VigilCore
import Foundation
import XCTest

final class ProcessGroupingTests: XCTestCase {
    private func sample(pid: Int32, ppid: Int32, name: String, bundle: String? = nil, cpu: Double = 1, mem: UInt64 = 100) -> ProcessSnapshot {
        ProcessSnapshot(
            pid: pid,
            ppid: ppid,
            uid: 501,
            username: "u",
            name: name,
            executablePath: "/usr/bin/\(name)",
            commandLine: name,
            bundleIdentifier: bundle,
            appName: bundle != nil ? name : nil,
            cpuPercent: cpu,
            memoryBytes: mem,
            residentBytes: mem,
            diskReadBytesPerSec: 0,
            diskWriteBytesPerSec: 0,
            totalDiskReadBytes: 0,
            totalDiskWriteBytes: 0,
            threadCount: 2,
            openFileCount: 0,
            startTime: 1000,
            hasDetailedUsage: true
        )
    }

    func testGroupingSumsResourcesByBundleIdentifier() {
        let procs = [
            sample(pid: 10, ppid: 1, name: "Chrome", bundle: "com.google.Chrome", cpu: 12, mem: 300),
            sample(pid: 11, ppid: 10, name: "Chrome Helper", bundle: "com.google.Chrome", cpu: 28, mem: 500),
            sample(pid: 20, ppid: 1, name: "zsh", bundle: nil, cpu: 2, mem: 50)
        ]

        let groups = ProcessGrouping.buildGroups(from: procs, sortField: .cpu, ascending: false)
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups[0].bundleIdentifier, "com.google.Chrome")
        XCTAssertEqual(groups[0].totalCPUPercent, 40, accuracy: 0.001)
        XCTAssertEqual(groups[0].totalMemoryBytes, 800)
        XCTAssertEqual(groups[0].primaryPID, 10)
    }

    func testTreeSearchRetainsAncestors() {
        let procs = [
            sample(pid: 1, ppid: 0, name: "launchd", cpu: 1),
            sample(pid: 100, ppid: 1, name: "Terminal", cpu: 5),
            sample(pid: 200, ppid: 100, name: "python3", cpu: 40),
            sample(pid: 300, ppid: 1, name: "Safari", cpu: 10)
        ]

        let rows = ProcessGrouping.buildTree(
            from: procs,
            query: "python",
            sortField: .cpu,
            ascending: false,
            collapsedPIDs: []
        )

        XCTAssertEqual(rows.map(\.process.pid), [1, 100, 200])
        XCTAssertEqual(rows.map(\.depth), [0, 1, 2])
    }

    @MainActor
    func testMonitoringEngineCollectOncePersistsHistory() async throws {
        let dbPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("vigil-engine-\(UUID().uuidString).sqlite").path
        let store = try HistoryStore(path: dbPath)
        let suite = UserDefaults(suiteName: "vigil.test.\(UUID().uuidString)")!
        let settings = AppSettings(defaults: suite)
        let engine = try MonitoringEngine(historyStore: store, settings: settings)

        await engine.collectOnce()
        XCTAssertFalse(engine.latestProcesses.isEmpty)
        XCTAssertEqual(engine.liveSystemHistory.count, 1)

        let stats = try await store.databaseStats()
        XCTAssertEqual(stats.systemSampleCount, 1)
        XCTAssertGreaterThan(stats.processSampleCount, 0)
    }
}
