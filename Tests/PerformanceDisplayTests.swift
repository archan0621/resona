import XCTest
@testable import Resona

final class PerformanceDisplayTests: XCTestCase {
    func testLiveProcessReadingUsesCurrentFootprint() throws {
        let first = try XCTUnwrap(ProcessReading.current())
        let second = try XCTUnwrap(ProcessReading.current())
        XCTAssertGreaterThan(first.footprint, 0)
        XCTAssertGreaterThanOrEqual(second.time, first.time)
        XCTAssertGreaterThanOrEqual(second.cpuSeconds, first.cpuSeconds)
    }

    func testCPUUsesActualIntervalAndSupportsMultipleCores() {
        var history = PerformanceHistory()
        history.append(ProcessReading(time: 10, cpuSeconds: 4, footprint: 524_288_000))
        XCTAssertNil(history.current?.cpu)
        XCTAssertEqual(history.current?.memory, 500)
        history.append(ProcessReading(time: 12, cpuSeconds: 7, footprint: 1_073_741_824))
        XCTAssertEqual(history.current?.cpu, 150)
        XCTAssertEqual(PerformanceHistory.memory(history.current?.memory), "1.00 GiB")
        history.append(ProcessReading(time: 13, cpuSeconds: 7, footprint: 1024))
        XCTAssertEqual(history.current?.cpu, 0)
    }

    func testUnavailableSamplesAndSleepsDoNotFabricateActivity() {
        var history = PerformanceHistory()
        history.append(ProcessReading(time: 1, cpuSeconds: 1, footprint: 1024))
        history.append(nil)
        XCTAssertNil(history.current)
        history.append(ProcessReading(time: 3, cpuSeconds: 2, footprint: 1024))
        XCTAssertNil(history.current?.cpu)
        history.append(ProcessReading(time: 63, cpuSeconds: 4, footprint: 1024))
        XCTAssertNil(history.current?.cpu)
        XCTAssertEqual(history.samples.map(\.time), [3, 63])
        history.append(ProcessReading(time: 64, cpuSeconds: 3, footprint: 1024))
        XCTAssertNil(history.current?.cpu)
        XCTAssertEqual(history.samples.map(\.time), [63, 64])
    }
}
