import XCTest
@testable import JiseiEngine

final class StateTimerEdgeTests: XCTestCase {
    var dir: URL!
    var paths: [URL]!
    var clock: FakeClock!
    var store: StateStore!
    var keeper: TimerKeeper!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("jisei-edge-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        paths = [dir.appendingPathComponent("a.json"), dir.appendingPathComponent("b.json")]
        clock = FakeClock()
        store = StateStore(paths: paths)
        keeper = TimerKeeper(clock: clock, store: store)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    // MARK: StateStore

    func testStateRoundTripRandom() throws {
        for seed in UInt64(1)...300 {
            var g = SplitMix64(seed: seed)
            let s = BlockState(endWall: Date(timeIntervalSince1970: Double.random(in: -1e10...1e11, using: &g)),
                               remaining: Double.random(in: -1e6...1e12, using: &g),
                               lastSeenWall: Date(timeIntervalSince1970: Double.random(in: 0...4e9, using: &g)),
                               lastMonotonic: Double.random(in: 0...1e9, using: &g),
                               bootID: String((0..<Int.random(in: 0...40, using: &g)).map { _ in Character(UnicodeScalar(UInt8.random(in: 32...126, using: &g))) }),
                               meta: Bool.random(using: &g) ? Data((0..<Int.random(in: 0...2000, using: &g)).map { _ in UInt8.random(in: 0...255, using: &g) }) : nil)
            try store.save(s)
            XCTAssertEqual(store.load(), .state(s), "seed \(seed)")
        }
    }

    func testTruncatedCopyAtEveryByteFallsBackToOther() throws {
        try keeper.start(duration: 600, meta: Data("meta".utf8))
        let good = try Data(contentsOf: paths[0])
        for cut in stride(from: 0, to: good.count, by: 3) {
            try good.prefix(cut).write(to: paths[1])
            if case .state = store.load() {} else { XCTFail("cut \(cut): expected the intact copy to be used") }
            try good.prefix(cut).write(to: paths[0]); try good.write(to: paths[1])
            if case .state = store.load() {} else { XCTFail("cut \(cut) on copy 0") }
            try good.write(to: paths[0])
        }
    }

    func testBothCorruptIsUnreadableNeverNone() throws {
        try keeper.start(duration: 600)
        for junk in [Data(), Data("{".utf8), Data("null".utf8), Data("{\"remaining\":\"x\"}".utf8), Data(repeating: 0, count: 1000), Data([0xff, 0xfe])] {
            for p in paths! { try junk.write(to: p) }
            XCTAssertEqual(store.load(), .unreadable, "\(junk.count) bytes")
            XCTAssertEqual(try keeper.status(), .unreadable)
            XCTAssertEqual(try Data(contentsOf: paths[0]), junk, "fail-strict status() must not overwrite unreadable state")
        }
    }

    func testOneCopyHealsFromOther() throws {
        try keeper.start(duration: 600)
        try Data("junk".utf8).write(to: paths[1])
        clock.advance(10)
        XCTAssertEqual(try keeper.status(), .active(remaining: 590))
        XCTAssertEqual(store.paths.map { try? JSONDecoder().decode(BlockState.self, from: Data(contentsOf: $0)).remaining }, [590, 590])
    }

    // MARK: TimerKeeper

    func testDurationEdges() throws {
        try keeper.start(duration: 0); XCTAssertEqual(try keeper.status(), .expired)
        try keeper.start(duration: -50); XCTAssertEqual(try keeper.status(), .expired)
        try keeper.start(duration: 1e15)
        clock.advance(1e6)
        guard case .active(let r) = try keeper.status() else { return XCTFail("huge duration should stay active") }
        XCTAssertEqual(r, 1e15 - 1e6, accuracy: 1)
        for bad in [Double.infinity, -.infinity, .nan] {
            try? FileManager.default.removeItem(at: paths[0]); try? FileManager.default.removeItem(at: paths[1])
            XCTAssertThrowsError(try keeper.start(duration: bad), "\(bad)")
            XCTAssertEqual(store.load(), .none, "a failed start must not leave a half-written state (\(bad))")
        }
    }

    func testWallExtremesNeverShortenOrCrash() throws {
        try keeper.start(duration: 1000)
        clock.jumpWall(by: 1e12); XCTAssertEqual(try keeper.status(), .active(remaining: 1000))
        clock.jumpWall(by: -3e12); XCTAssertEqual(try keeper.status(), .active(remaining: 1000))
        clock.jumpWall(by: 1e300); XCTAssertEqual(try keeper.status(), .active(remaining: 1000))
        clock.jumpWall(by: -1e300); XCTAssertEqual(try keeper.status(), .active(remaining: 1000))
    }

    // Randomised timeline of advances, sleeps, wall jumps and reboots. Remaining must follow
    // duration minus elapsed monotonic time exactly; reboots and wall changes never credit time.
    func testRandomTimelineProperty() throws {
        for seed in UInt64(1)...150 {
            var g = SplitMix64(seed: seed)
            try? FileManager.default.removeItem(at: paths[0]); try? FileManager.default.removeItem(at: paths[1])
            let c = FakeClock(); let k = TimerKeeper(clock: c, store: store)
            let duration = Double(Int.random(in: 60...86_400, using: &g))
            try k.start(duration: duration)
            var model = duration
            var last = duration
            for step in 0..<40 {
                switch Int.random(in: 0..<5, using: &g) {
                case 0, 1: let s = Double(Int.random(in: 0...600, using: &g)); c.advance(s); model -= s
                case 2: let s = Double(Int.random(in: 0...20_000, using: &g)); c.sleep(s); model -= s
                case 3: c.jumpWall(by: Double(Int.random(in: -1_000_000...1_000_000, using: &g)))
                default: _ = try k.status(); c.reboot(offFor: Double(Int.random(in: 0...100_000, using: &g)))
                }
                switch try k.status() {
                case .active(let r):
                    XCTAssertEqual(r, model, accuracy: 1e-6, "seed \(seed) step \(step)")
                    XCTAssertLessThanOrEqual(r, last + 1e-6, "seed \(seed) step \(step): remaining went UP")
                    last = r
                case .expired: XCTAssertLessThanOrEqual(model, 1e-6, "seed \(seed) step \(step): expired early"); model = 0
                    XCTAssertEqual(try k.status(), .expired); last = 0
                default: XCTFail("seed \(seed) step \(step): unexpected state")
                }
                if model <= 0 { break }
            }
        }
    }

    // Reboot without a status() checkpoint just before it: the lost interval is not credited (documented fail-strict).
    func testRebootLosesUncheckpointedTimeButNeverShortens() throws {
        try keeper.start(duration: 1000)
        clock.advance(400)
        clock.reboot(offFor: 5000)
        XCTAssertEqual(try keeper.status(), .active(remaining: 1000))
    }

    func testSameBootIDAfterRebootDoesNotCreditOrGoNegative() throws {
        try keeper.start(duration: 1000)
        clock.advance(500); _ = try keeper.status()
        clock.reboot(offFor: 10, newBootID: "boot-1")   // boot id collision (or "" when sysctl fails)
        guard case .active(let r) = try keeper.status() else { return XCTFail() }
        XCTAssertGreaterThanOrEqual(r, 500); XCTAssertLessThanOrEqual(r, 500 + 1e-6)
        clock.advance(100)
        XCTAssertEqual(try keeper.status(), .active(remaining: 400))
    }

    // MARK: PFController with a fake pfctl

    func pfFake(rulesOut: @escaping () -> String = { "" }, xFails: Bool = false) -> FakeProcessRunner {
        let f = FakeProcessRunner()
        f.result = { _, args in
            if args == ["-E"] { return ProcessResult(stderr: "Token : 99\n") }
            if args == ["-s", "info"] { return ProcessResult(stdout: "Status: Enabled\n") }
            if args.first == "-X" { return xFails ? ProcessResult(stderr: "pfctl: Invalid token\n", exitCode: 1) : ProcessResult() }
            if args.suffix(2) == ["-s", "rules"] { return ProcessResult(stdout: rulesOut()) }
            return ProcessResult()
        }
        return f
    }

    // After a reboot pf tokens are gone; if `pfctl -X <stale>` fails, clear() must still finish, or the daemon retries (and logs) forever.
    // NOTE: real `pfctl -X <bad token>` exit status needs a root check; the fake models it failing.
    func testClearWithStaleTokenDoesNotWedge() throws {
        let tokenFile = dir.appendingPathComponent("pf-token")
        try Data("12345".utf8).write(to: tokenFile)
        let pf = PFController(anchor: "com.apple/jisei", runner: pfFake(xFails: true), tokenFile: tokenFile)
        XCTAssertNoThrow(try pf.clear(), "clear() throws on a stale token and never removes the token file, so every later clear fails too")
        XCTAssertFalse(FileManager.default.fileExists(atPath: tokenFile.path))
    }

    func testRulesFileIsPrivate() throws {
        let tokenFile = dir.appendingPathComponent("pf-token")
        let pf = PFController(anchor: "com.apple/jisei", runner: pfFake(), tokenFile: tokenFile)
        try pf.apply("block return out proto tcp from any to 192.0.2.1\n")
        for f in [tokenFile, pf.rulesFile] {
            XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: f.path)[.posixPermissions] as? Int, 0o600, f.lastPathComponent)
        }
    }

    func testRuleCountAndTokenParsingEdges() {
        XCTAssertEqual(PFController.ruleCount(""), 0)
        XCTAssertEqual(PFController.ruleCount("# block\n  block return out\nblock return out proto tcp\npass out\n\n"), 2, "comments and indented lines are not rules")
        XCTAssertNil(PFController.parseToken("Token : \n")); XCTAssertNil(PFController.parseToken("Token : 12ab\n")); XCTAssertNil(PFController.parseToken("Token: 5\n"))
        XCTAssertEqual(PFController.parseToken("x\nToken : 7\nToken : 8\n"), "7")
    }
}
