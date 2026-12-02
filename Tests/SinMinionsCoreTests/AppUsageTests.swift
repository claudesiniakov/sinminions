import XCTest
@testable import SinMinionsCore

final class AppUsageTests: XCTestCase {
    func testFirstSampleIsZero() {
        var meter = AppUsageMeter()
        let usage = meter.sample(at: 100, cpuSeconds: 5, residentBytes: 120_000_000)
        XCTAssertEqual(usage.cpuFraction, 0)
        XCTAssertEqual(usage.residentBytes, 120_000_000)
    }

    func testFractionIsCpuDeltaOverWall() {
        var meter = AppUsageMeter()
        _ = meter.sample(at: 100, cpuSeconds: 5, residentBytes: 1)
        let usage = meter.sample(at: 102, cpuSeconds: 5.5, residentBytes: 1)
        XCTAssertEqual(usage.cpuFraction, 0.25, accuracy: 0.0001)
    }

    func testMultiCoreMayExceedOne() {
        var meter = AppUsageMeter()
        _ = meter.sample(at: 0, cpuSeconds: 0, residentBytes: 1)
        let usage = meter.sample(at: 1, cpuSeconds: 2, residentBytes: 1)
        XCTAssertEqual(usage.cpuFraction, 2, accuracy: 0.0001)
    }

    func testResetStartsOver() {
        var meter = AppUsageMeter()
        _ = meter.sample(at: 0, cpuSeconds: 0, residentBytes: 1)
        _ = meter.sample(at: 1, cpuSeconds: 1, residentBytes: 1)
        meter.reset()
        XCTAssertEqual(meter.sample(at: 2, cpuSeconds: 5, residentBytes: 1).cpuFraction, 0)
    }

    func testClockGoingBackwardsDoesNotProduceGarbage() {
        var meter = AppUsageMeter()
        _ = meter.sample(at: 10, cpuSeconds: 1, residentBytes: 1)
        let usage = meter.sample(at: 9, cpuSeconds: 2, residentBytes: 1)
        XCTAssertEqual(usage.cpuFraction, 0)
    }

    func testReadOwnProcess() throws {
        let first = try XCTUnwrap(ProcessUsage.read(), "proc_pid_rusage должен читать свой процесс")
        XCTAssertGreaterThan(first.cpuSeconds, 0)
        XCTAssertGreaterThan(first.residentBytes, 0)
    }
}
