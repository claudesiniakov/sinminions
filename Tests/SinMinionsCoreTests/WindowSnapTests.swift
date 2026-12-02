import XCTest
@testable import SinMinionsCore

final class WindowSnapTests: XCTestCase {
    private let terminal = CGRect(x: 100, y: 200, width: 400, height: 300)

    func testSnapsLeftEdgesWhenClose() {
        let frame = CGRect(x: 105, y: 700, width: 200, height: 200)
        let snapped = WindowSnap.snap(frame, to: [terminal])
        XCTAssertEqual(snapped.minX, terminal.minX)
        XCTAssertEqual(snapped.minY, frame.minY, "по вертикали далеко — не двигаем")
    }

    func testSnapsRightEdgeToRightEdge() {
        let frame = CGRect(x: 305, y: 700, width: 200, height: 200)
        let snapped = WindowSnap.snap(frame, to: [terminal])
        XCTAssertEqual(snapped.maxX, terminal.maxX)
    }

    func testSnapsCenter() {
        let frame = CGRect(x: 204, y: 700, width: 200, height: 200)
        let snapped = WindowSnap.snap(frame, to: [terminal])
        XCTAssertEqual(snapped.midX, terminal.midX)
    }

    func testNoSnapWhenFar() {
        let frame = CGRect(x: 1000, y: 1000, width: 200, height: 200)
        XCTAssertEqual(WindowSnap.snap(frame, to: [terminal]), frame)
    }

    func testSnapsVerticallyAndOverlapAllowed() {
        let frame = CGRect(x: 100, y: 305, width: 200, height: 200)
        let snapped = WindowSnap.snap(frame, to: [terminal])
        XCTAssertEqual(snapped.maxY, terminal.maxY)
        XCTAssertTrue(snapped.intersects(terminal), "наложение разрешено")
    }

    func testEmptyTargets() {
        let frame = CGRect(x: 10, y: 10, width: 100, height: 100)
        XCTAssertEqual(WindowSnap.snap(frame, to: []), frame)
    }
}
