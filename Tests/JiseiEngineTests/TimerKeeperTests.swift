import XCTest
@testable import JiseiEngine

final class TimerKeeperTests: XCTestCase {
    var dir: URL!
    var clock: FakeClock!
    var paths: [URL]!
    var keeper: TimerKeeper!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        paths = [dir.appendingPathComponent("a.json"), dir.appendingPathComponent("b.json")]
        clock = FakeClock()
        keeper = TimerKeeper(clock: clock, store: StateStore(paths: paths))
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func testNoState() throws { XCTAssertEqual(try keeper.status(), .none) }

    func testNormalPassage() throws {
        try keeper.start(duration: 100)
        clock.advance(30)
        XCTAssertEqual(try keeper.status(), .active(remaining: 70))
    }

    func testEndsExactlyAtTime() throws {
        try keeper.start(duration: 100)
        clock.advance(99.5)
        XCTAssertEqual(try keeper.status(), .active(remaining: 0.5))
        clock.advance(0.5)
        XCTAssertEqual(try keeper.status(), .expired)
    }

    func testWallForwardJumpIgnored() throws {
        try keeper.start(duration: 100)
        clock.jumpWall(by: 10_000)
        XCTAssertEqual(try keeper.status(), .active(remaining: 100))
    }

    func testWallBackwardJumpIgnored() throws {
        try keeper.start(duration: 100)
        clock.advance(40)
        clock.jumpWall(by: -10_000)
        XCTAssertEqual(try keeper.status(), .active(remaining: 60))
        clock.advance(60)
        XCTAssertEqual(try keeper.status(), .expired)
    }

    func testSleepCounts() throws {
        try keeper.start(duration: 100)
        clock.sleep(80)
        XCTAssertEqual(try keeper.status(), .active(remaining: 20))
    }

    func testRebootExtendsByGap() throws {
        try keeper.start(duration: 100)
        clock.advance(30)
        _ = try keeper.status()
        clock.reboot(offFor: 500)
        XCTAssertEqual(try keeper.status(), .active(remaining: 70))
        clock.advance(70)
        XCTAssertEqual(try keeper.status(), .expired)
    }

    func testRebootWithWallBehindNeverShortens() throws {
        try keeper.start(duration: 100)
        clock.advance(30)
        _ = try keeper.status()
        clock.reboot(offFor: -5_000)
        XCTAssertEqual(try keeper.status(), .active(remaining: 70))
        clock.advance(10)
        XCTAssertEqual(try keeper.status(), .active(remaining: 60))
    }

    func testClockForwardThenReboot() throws {
        try keeper.start(duration: 100)
        clock.jumpWall(by: 1_000_000)
        _ = try keeper.status()
        clock.reboot()
        XCTAssertEqual(try keeper.status(), .active(remaining: 100))
    }

    func testOneCopyMissing() throws {
        try keeper.start(duration: 100)
        try FileManager.default.removeItem(at: paths[0])
        clock.advance(10)
        XCTAssertEqual(try keeper.status(), .active(remaining: 90))
    }

    func testOneCopyCorrupt() throws {
        try keeper.start(duration: 100)
        try Data("garbage".utf8).write(to: paths[1])
        clock.advance(10)
        XCTAssertEqual(try keeper.status(), .active(remaining: 90))
    }

    func testBothCorruptIsUnreadableNotNone() throws {
        try keeper.start(duration: 100)
        for p in paths { try Data("garbage".utf8).write(to: p) }
        XCTAssertEqual(try keeper.status(), .unreadable)
    }

    func testCorruptPlusMissingIsUnreadable() throws {
        try keeper.start(duration: 100)
        try FileManager.default.removeItem(at: paths[0])
        try Data("garbage".utf8).write(to: paths[1])
        XCTAssertEqual(try keeper.status(), .unreadable)
    }
}
