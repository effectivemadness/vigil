import VigilCore
import Foundation
import XCTest

final class ProcessCollectorTests: XCTestCase {
    func testCollectsCurrentProcessAndDeltas() async throws {
        let collector = ProcessCollector()
        let first = collector.collect()
        XCTAssertFalse(first.isEmpty, "Should collect running processes on macOS")

        let myPID = ProcessInfo.processInfo.processIdentifier
        let me1 = try XCTUnwrap(first.first(where: { $0.pid == myPID }), "Current test process must appear")
        XCTAssertGreaterThan(me1.memoryBytes, 0)
        XCTAssertGreaterThan(me1.threadCount, 0)
        XCTAssertTrue(me1.hasDetailedUsage)

        // Generate a tiny bit of CPU + file write work to verify non-negative delta calculation.
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("vigil-test-\(UUID().uuidString).bin")
        let payload = Data(repeating: 0xAB, count: 512 * 1024)
        try payload.write(to: tempURL, options: .atomic)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        var acc: UInt64 = 0
        for i in 1..<200_000 {
            acc &+= UInt64(i)
        }
        XCTAssertGreaterThan(acc, 0)

        try await Task.sleep(nanoseconds: 120_000_000)

        let second = collector.collect()
        let me2 = try XCTUnwrap(second.first(where: { $0.pid == myPID }))
        XCTAssertGreaterThanOrEqual(me2.cpuPercent, 0)
        XCTAssertGreaterThanOrEqual(me2.diskReadBytesPerSec, 0)
        XCTAssertGreaterThanOrEqual(me2.diskWriteBytesPerSec, 0)

        let openFDs = collector.countOpenFiles(pid: myPID)
        XCTAssertGreaterThan(openFDs, 0)
    }
}
