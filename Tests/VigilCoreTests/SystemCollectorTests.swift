import VigilCore
import Foundation
import XCTest

final class SystemCollectorTests: XCTestCase {
    func testCollectsSystemMetrics() async throws {
        let collector = SystemCollector()
        XCTAssertGreaterThan(collector.hardwareInfo.logicalCoreCount, 0)
        XCTAssertGreaterThan(collector.hardwareInfo.physicalMemoryBytes, 0)

        let snap1 = collector.collect(processCount: 100, threadCount: 500)
        XCTAssertEqual(snap1.perCoreUsage.count, collector.hardwareInfo.logicalCoreCount)
        XCTAssertGreaterThan(snap1.memory.totalBytes, 0)
        XCTAssertGreaterThan(snap1.memory.usedBytes, 0)
        XCTAssertGreaterThan(snap1.uptimeSeconds, 0)
        XCTAssertEqual(snap1.loadAverage.count, 3)
        XCTAssertFalse(snap1.disk.volumes.isEmpty)

        try await Task.sleep(nanoseconds: 150_000_000)

        let snap2 = collector.collect(processCount: 100, threadCount: 500)
        XCTAssertGreaterThanOrEqual(snap2.cpuTotalPercent, 0)
        XCTAssertLessThanOrEqual(snap2.cpuTotalPercent, 100)
        XCTAssertGreaterThanOrEqual(snap2.disk.readBytesPerSec, 0)
        XCTAssertGreaterThanOrEqual(snap2.disk.writeBytesPerSec, 0)
        XCTAssertGreaterThanOrEqual(snap2.network.bytesInPerSec, 0)
        XCTAssertGreaterThanOrEqual(snap2.network.bytesOutPerSec, 0)
    }
}
