import XCTest
@testable import JiseiDaemonCore
import JiseiEngine
import JiseiShared

struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

final class DaemonEdgeTests: XCTestCase {
    var dir: URL!
    var clock: FakeClock!
    var runner: FakeProcessRunner!
    var store: StateStore!
    var hostsURL: URL!
    var logs: [String] = []
    var anchorRules = ""
    let originalHosts = "127.0.0.1\tlocalhost\n"
    let resolver = FakeResolver(["a.invalid": ["192.0.2.1"], "b.invalid": ["192.0.2.2"], "c.invalid": ["192.0.2.3"], "d.invalid": ["2001:db8::4"]])

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("jisei-dedge-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        hostsURL = dir.appendingPathComponent("hosts")
        try originalHosts.write(to: hostsURL, atomically: true, encoding: .utf8)
        store = StateStore(paths: [dir.appendingPathComponent("a.json"), dir.appendingPathComponent("b.json")])
        clock = FakeClock()
        runner = FakeProcessRunner()
        runner.result = { [unowned self] _, args in
            if args == ["-E"] { return ProcessResult(stderr: "Token : 42\n") }
            if args == ["-s", "info"] { return ProcessResult(stdout: "Status: Enabled\n") }
            if args.suffix(2) == ["-s", "rules"] { return ProcessResult(stdout: anchorRules) }
            if args.first == "-a", args.contains("-f"), !args.contains("-T"), let f = args.last, let t = try? String(contentsOfFile: f, encoding: .utf8) { anchorRules = t }
            if args.suffix(2) == ["-F", "all"] { anchorRules = "" }
            return ProcessResult()
        }
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func makeDaemon(resolver r: Resolver? = nil, calendar: Calendar = .current) -> Daemon {
        Daemon(clock: clock, store: store, pf: PFController(anchor: "com.apple/jisei", runner: runner, tokenFile: dir.appendingPathComponent("token")),
               hosts: HostsController(path: hostsURL), resolver: r ?? resolver, calendar: calendar, log: { [unowned self] in logs.append($0) })
    }
    func start(_ d: Daemon, duration: Int = 600, mode: Mode = .blocklist, delay: Int? = nil, entries e: [String] = ["a.invalid", "b.invalid"]) -> Response {
        d.handle(.startBlock(entries: e, mode: mode, options: Options(emergencyDelaySeconds: delay), durationSeconds: duration))
    }
    func run(_ d: Daemon, seconds: Int) { for _ in 0..<seconds { clock.advance(1); d.tick() } }
    /// 5 s ticks: same lifecycle, a fifth of the work.
    func runFast(_ d: Daemon, seconds: Int) { var left = seconds; while left > 0 { let s = min(5, left); clock.advance(Double(s)); d.tick(); left -= s } }
    var hostsText: String { (try? String(contentsOf: hostsURL, encoding: .utf8)) ?? "" }

    // MARK: limits

    func testDurationAndDelayBoundaries() {
        for (dur, shouldOK) in [(Int.min, false), (-1, false), (0, false), (59, false), (60, true), (86_399, true), (86_400, true), (86_401, false), (Int.max, false)] {
            let d = makeDaemon()
            let r = start(d, duration: dur)
            XCTAssertEqual(r.ok, shouldOK, "duration \(dur): \(r.error ?? "")")
            if shouldOK { run(d, seconds: 0); _ = d.handle(.extendBlock(seconds: 1)) }
            // fresh state per row
            try? FileManager.default.removeItem(at: store.paths[0]); try? FileManager.default.removeItem(at: store.paths[1])
            let d2 = makeDaemon(); d2.start()   // boot with no state clears rules
            try? originalHosts.write(to: hostsURL, atomically: true, encoding: .utf8)
        }
        for (delay, shouldOK) in [(Int.min, false), (0, false), (59, false), (60, true), (86_400, true), (86_401, false), (Int.max, false)] {
            let d = makeDaemon()
            XCTAssertEqual(start(d, duration: 600, delay: delay).ok, shouldOK, "delay \(delay)")
            try? FileManager.default.removeItem(at: store.paths[0]); try? FileManager.default.removeItem(at: store.paths[1])
            makeDaemon().start()
        }
    }

    func testRejectedStartTouchesNothing() {
        let d = makeDaemon()
        for bad: [String] in [[], ["bad host!"], ["a.invalid", "*"], [String(repeating: "a", count: 400)], Array(repeating: "a.invalid", count: 10_001)] {
            XCTAssertFalse(start(d, entries: bad).ok)
        }
        XCTAssertFalse(start(d, duration: 5).ok)
        XCTAssertTrue(runner.calls.isEmpty, "rejects must not run pfctl")
        XCTAssertEqual(hostsText, originalHosts)
        XCTAssertEqual(store.load(), .none)
    }

    func testExtendOverflowAndRejectsLeaveStateUntouched() {
        let d = makeDaemon(); _ = start(d, duration: 600)
        let before = store.load()
        for s in [Int.min, Int.min + 1, -1, 0, Int.max, Int.max - 1, 1 << 62, 1 << 53, 86_400, 86_401] {
            XCTAssertFalse(d.handle(.extendBlock(seconds: s)).ok, "extend \(s)")
        }
        XCTAssertEqual(store.load(), before)
        XCTAssertTrue(d.handle(.extendBlock(seconds: 1)).ok)
    }

    // The 1 MiB frame cap applies to responses too: a status that cannot be sent is a block the user cannot inspect.
    func testStatusOfLargeBlockFitsInOneFrame() throws {
        let d = makeDaemon()
        func name(_ i: Int) -> String { "a\(String(format: "%08d", i))" + String(repeating: "x", count: 54) + "." + String(repeating: "y", count: 63) + "." + String(repeating: "z", count: 63) + ".com" }
        XCTAssertTrue(start(d, entries: [name(0)]).ok)
        var i = 1
        while i < BlockEntry.maxEntries {
            let batch = (i..<min(i + 3000, BlockEntry.maxEntries)).map(name)
            let r = d.handle(.addEntries(batch))
            XCTAssertTrue(r.ok, r.error ?? ""); i += batch.count
        }
        let st = d.handle(.status)
        XCTAssertEqual(st.entryCount, BlockEntry.maxEntries)
        let size = try JSONEncoder().encode(st).count
        XCTAssertLessThanOrEqual(size, Frame.maxSize, "status of a 10,000-entry block is \(size) bytes; Frame.write refuses it, so `jisei status` fails")
    }

    func testAddEntriesCapAndCanonicalDedupe() {
        let d = makeDaemon(); _ = start(d, entries: ["a.invalid"])
        XCTAssertEqual(d.handle(.addEntries(["A.INVALID", " a.invalid ", "a.invalid"])).entryCount, 1, "same entry in other spellings must not count again")
        let over = (0..<BlockEntry.maxEntries).map { "h\($0).invalid" }
        let before = d.handle(.status).entryCount
        XCTAssertFalse(d.handle(.addEntries(over)).ok, "total over 10,000 is refused")
        XCTAssertEqual(d.handle(.status).entryCount, before, "a refused add leaves entries unchanged")
    }

    func testExpiredButNotTickedBlockDoesNotBlockNewStartOrAllowExtend() {
        let d = makeDaemon(); _ = start(d, duration: 60)
        clock.advance(61)   // no tick: the 1 s timer has not noticed yet
        XCTAssertFalse(d.handle(.extendBlock(seconds: 600)).ok, "a block that already ended must not be revivable by extend")
        XCTAssertEqual(d.handle(.status).state, "none")
        XCTAssertTrue(start(d, duration: 60, entries: ["c.invalid"]).ok)
        XCTAssertTrue(hostsText.contains("c.invalid")); XCTAssertFalse(hostsText.contains("a.invalid"))
    }

    // Cheating persona: wrong or look-alike phrases, early confirms, repeated requests.
    func testEmergencyPhraseAndDelayEdges() {
        let d = makeDaemon(); _ = start(d, duration: 7200, delay: 120)
        let p = Constants.emergencyPhrase
        XCTAssertFalse(d.handle(.confirmEmergencyExit(phrase: p)).ok, "not requested")
        XCTAssertTrue(d.handle(.requestEmergencyExit).ok)
        run(d, seconds: 60)
        XCTAssertTrue(d.handle(.requestEmergencyExit).ok)   // asking again must not restart the countdown
        XCTAssertFalse(d.handle(.confirmEmergencyExit(phrase: p)).ok, "too early")
        run(d, seconds: 61)
        for bad in ["", p + " ", " " + p, p.uppercased(), p.lowercased(), String(p.dropLast()), p.replacingOccurrences(of: "a", with: "а"), p + "\n", p.replacingOccurrences(of: " ", with: "\u{00A0}")] {
            XCTAssertFalse(d.handle(.confirmEmergencyExit(phrase: bad)).ok, bad.debugDescription)
        }
        XCTAssertEqual(d.handle(.status).state, "active")
        XCTAssertTrue(d.handle(.confirmEmergencyExit(phrase: p)).ok)
        XCTAssertEqual(d.handle(.status).state, "none"); XCTAssertEqual(hostsText, originalHosts); XCTAssertEqual(anchorRules, "")
    }

    // Property: with random timing, extends and re-requests, confirm succeeds iff the full delay has passed since the FIRST request.
    func testEmergencyDelayNeverBypassedRandom() {
        for seed in UInt64(1)...12 {
            var g = SplitMix64(seed: seed)
            try? FileManager.default.removeItem(at: store.paths[0]); try? FileManager.default.removeItem(at: store.paths[1])
            let d = makeDaemon(); d.start()
            let delay = Int.random(in: 60...900, using: &g)
            XCTAssertTrue(start(d, duration: 80_000, delay: delay).ok, "seed \(seed)")
            var requestedAt: Double?
            for step in 0..<40 {
                switch Int.random(in: 0..<5, using: &g) {
                case 0: if requestedAt == nil { requestedAt = clock.monotonic }; XCTAssertTrue(d.handle(.requestEmergencyExit).ok)
                case 1: XCTAssertTrue(d.handle(.extendBlock(seconds: Int.random(in: 1...500, using: &g))).ok)
                default: runFast(d, seconds: Int.random(in: 1...120, using: &g))
                }
                let r = d.handle(.confirmEmergencyExit(phrase: Constants.emergencyPhrase))
                let elapsed = requestedAt.map { clock.monotonic - $0 }
                if r.ok {
                    XCTAssertNotNil(elapsed, "seed \(seed) step \(step): exit without a request")
                    XCTAssertGreaterThanOrEqual(elapsed ?? 0, Double(delay) - 1.5, "seed \(seed) step \(step): exit confirmed after \(elapsed ?? -1)s of a \(delay)s delay")
                    break
                } else if let e = elapsed, e >= Double(delay) + 1.5 {
                    XCTFail("seed \(seed) step \(step): delay of \(delay)s passed (\(e)s) but confirm refused: \(r.error ?? "")")
                    break
                }
            }
        }
    }

    // Preview and real start must agree on counts.
    func testPreviewMatchesStart() {
        for (mode, e) in [(Mode.blocklist, ["a.invalid", "d.invalid", "192.0.2.0/24", "*:8080"]), (.allowlist, ["a.invalid", "google.com", "[2001:db8::5]:443"])] {
            let d = makeDaemon()
            let o = Options(allowLocalNetworks: true, includeCommonSubdomains: true)
            let p = d.handle(.previewBlock(entries: e, mode: mode, options: o, durationSeconds: 600))
            XCTAssertTrue(p.ok, p.error ?? "")
            XCTAssertEqual(anchorRules, "", "preview applies nothing")
            XCTAssertTrue(d.handle(.startBlock(entries: e, mode: mode, options: o, durationSeconds: 600)).ok)
            XCTAssertEqual(p.pfRuleCount, anchorRules.split(separator: "\n").filter { !$0.hasPrefix("#") && !$0.hasPrefix("table") }.count, "\(mode)")
            let hostsLinesOut = hostsText.split(separator: "\n").filter { $0.hasPrefix("0.0.0.0") || $0.hasPrefix("::\t") }.count
            XCTAssertEqual(p.hostsLineCount, hostsLinesOut, "\(mode)")
            run(d, seconds: 601)
        }
    }

    // MARK: random operation sequences

    // Invariants over arbitrary request/tick sequences: never a forbidden pfctl call; remaining only ever shrinks except via extend;
    // while active the hosts block and anchor are present, when idle both are clean.
    func testRandomOperationSequencesKeepInvariants() {
        let pool = ["a.invalid", "b.invalid", "c.invalid", "d.invalid", "bad host!", "192.0.2.0/24", "*.a.invalid", "x.invalid:443"]
        for seed in UInt64(1)...12 {
            var g = SplitMix64(seed: seed)
            try? FileManager.default.removeItem(at: store.paths[0]); try? FileManager.default.removeItem(at: store.paths[1])
            try? originalHosts.write(to: hostsURL, atomically: true, encoding: .utf8); anchorRules = ""
            let d = makeDaemon(); d.start()
            var lastRemaining: Double?
            for step in 0..<30 {
                let tag = "seed \(seed) step \(step)"
                var extended = false
                switch Int.random(in: 0..<9, using: &g) {
                case 0: _ = start(d, duration: [59, 60, 120, 600, 3600, 86_401][Int.random(in: 0..<6, using: &g)], mode: Bool.random(using: &g) ? .blocklist : .allowlist,
                                  entries: (0..<Int.random(in: 0...4, using: &g)).map { _ in pool[Int.random(in: 0..<pool.count, using: &g)] })
                case 1: extended = d.handle(.extendBlock(seconds: Int.random(in: -5...4000, using: &g))).ok
                case 2: _ = d.handle(.addEntries((0..<Int.random(in: 0...3, using: &g)).map { _ in pool[Int.random(in: 0..<pool.count, using: &g)] }))
                case 3: _ = d.handle(.requestEmergencyExit)
                case 4: _ = d.handle(.confirmEmergencyExit(phrase: Bool.random(using: &g) ? Constants.emergencyPhrase : "nope"))
                case 5: _ = d.handle(.status)
                default: runFast(d, seconds: Int.random(in: 1...300, using: &g))
                }
                let st = d.handle(.status)
                if st.state == "active", let r = st.remainingSeconds {
                    if let l = lastRemaining, !extended, l > 0 { XCTAssertLessThanOrEqual(r, l + 4_001, "\(tag)") }   // only a start can reset it
                    XCTAssertTrue(hostsText.contains("# BEGIN JISEI"), "\(tag): active but hosts block missing")
                    XCTAssertTrue(hostsText.hasPrefix(originalHosts), "\(tag): foreign hosts lines altered")
                    lastRemaining = r
                } else if st.state == "none" {
                    runFast(d, seconds: 1)   // pending clears retry on the next tick
                    XCTAssertEqual(hostsText, originalHosts, "\(tag): idle but hosts not clean")
                    XCTAssertEqual(anchorRules, "", "\(tag): idle but anchor not clean")
                    lastRemaining = nil
                }
                for c in runner.calls {
                    XCTAssertFalse(c.args.contains("-d") || c.args.contains("states") || c.args.contains("/etc/pf.conf"), "\(tag): forbidden pfctl call \(c.args)")
                }
            }
        }
    }

    func testConcurrentHandlersAndTicksStayConsistent() {
        let d = makeDaemon(); _ = start(d, duration: 3600)
        let ops: [Request] = [.status, .extendBlock(seconds: 1), .addEntries(["c.invalid"]), .requestEmergencyExit, .listSchedules, .confirmEmergencyExit(phrase: "x")]
        DispatchQueue.concurrentPerform(iterations: 400) { i in
            if i % 7 == 0 { d.tick() } else { _ = d.handle(ops[i % ops.count]) }
        }
        let st = d.handle(.status)
        XCTAssertEqual(st.state, "active")
        XCTAssertEqual(st.entryCount, 3)
        XCTAssertTrue(d.handle(.extendBlock(seconds: 1)).ok)
        XCTAssertTrue(hostsText.contains("c.invalid"))
    }

    // MARK: schedules

    func testScheduleValidationEdges() {
        let d = makeDaemon()
        func s(_ name: String = "ok", days: [Int] = [1], start: String = "09:00", dur: Int = 3600, entries: [String] = ["a.invalid"]) -> Request {
            .addSchedule(Schedule(name: name, weekdays: days, start: start, durationSeconds: dur, entries: entries, mode: .blocklist, options: Options()))
        }
        XCTAssertTrue(d.handle(s()).ok)
        for (label, r) in [("day 0", s(days: [0])), ("day 8", s(days: [8])), ("negative day", s(days: [-1])), ("no days", s(days: [])), ("9:00", s(start: "9:00")), ("24:00", s(start: "24:00")),
                           ("09:60", s(start: "09:60")), ("trailing space", s(start: "09:00 ")), ("arabic digits", s(start: "٠٩:٠٠")), ("+9:00", s(start: "+9:00")), ("-9:00", s(start: "-9:00")), ("09:-5", s(start: "09:-5")), ("empty start", s(start: "")),
                           ("dur 59", s(dur: 59)), ("dur 86401", s(dur: 86_401)), ("dur min", s(dur: Int.min)), ("bad entry", s(entries: ["bad host!"])), ("no entries", s(entries: [])),
                           ("name ../x", s("../x")), ("empty name", s(""))] {
            XCTAssertFalse(d.handle(r).ok, label)
        }
        XCTAssertEqual(d.handle(.listSchedules).schedules.count, 1)
        XCTAssertTrue(d.handle(s(days: [1, 1, 1, 7])).ok, "duplicate weekdays are harmless")
        // persisted across restart
        XCTAssertEqual(makeDaemon().handle(.listSchedules).schedules.map(\.name), ["ok"])
    }

    func nyCalendar() -> Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/New_York")!; return c }

    /// Counts how many times a daily schedule fires while the local day is replayed in 5 s steps.
    func firesOnDay(year: Int, month: Int, day: Int, at hhmm: String, tz: String) -> Int {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: tz)!
        let midnight = cal.date(from: DateComponents(year: year, month: month, day: day, hour: 0, minute: 0))!
        let c = FakeClock(wall: midnight)
        let d = Daemon(clock: c, store: StateStore(paths: [dir.appendingPathComponent("s-a.json"), dir.appendingPathComponent("s-b.json")]),
                       pf: PFController(anchor: "com.apple/jisei", runner: runner, tokenFile: dir.appendingPathComponent("token")),
                       hosts: HostsController(path: hostsURL), resolver: resolver, calendar: cal, log: { [unowned self] in logs.append($0) })
        d.start(); logs = []
        XCTAssertTrue(d.handle(.addSchedule(Schedule(name: "s", weekdays: [1, 2, 3, 4, 5, 6, 7], start: hhmm, durationSeconds: 60, entries: ["a.invalid"], mode: .blocklist, options: Options()))).ok)
        for _ in 0..<(26 * 720) { c.advance(5); d.tick() }   // 26 h covers the 25 h day
        return logs.filter { $0.hasPrefix("schedule s: started") }.count
    }

    func testScheduleFiresOncePerDayAcrossDST() {
        // spring forward (02:00 -> 03:00): 02:30 does not exist. Fall back: 01:30 happens twice. Each run replays 26 h from local midnight (the spring day is 23 h, so it reaches the next day's 02:30 as well).
        XCTAssertEqual(firesOnDay(year: 2027, month: 3, day: 14, at: "02:30", tz: "America/New_York"), 2, "nonexistent local time must still fire exactly once per day (the 23 h day plus 3 h of the next)")
        XCTAssertEqual(firesOnDay(year: 2027, month: 11, day: 7, at: "01:30", tz: "America/New_York"), 1, "repeated local time must fire once, not twice")
        XCTAssertEqual(firesOnDay(year: 2027, month: 3, day: 14, at: "09:00", tz: "America/New_York"), 1, "control: ordinary time")
    }

    // A schedule that crosses midnight must still be running at 00:30 after a daemon restart.
    func testScheduleCrossingMidnightResumesAfterRestart() {
        let cal = nyCalendar()
        clock = FakeClock(wall: cal.date(from: DateComponents(year: 2027, month: 1, day: 12, hour: 0, minute: 30))!)   // a Tuesday
        let d = makeDaemon(calendar: cal)
        XCTAssertTrue(d.handle(.addSchedule(Schedule(name: "night", weekdays: [2], start: "23:00", durationSeconds: 4 * 3600, entries: ["a.invalid"], mode: .blocklist, options: Options()))).ok)  // Monday 23:00 -> Tue 03:00
        d.start(); d.tick()
        XCTAssertEqual(d.handle(.status).state, "active", "Monday's 23:00-03:00 window is still open at Tuesday 00:30")
        XCTAssertEqual(d.handle(.status).remainingSeconds ?? 0, 2.5 * 3600, accuracy: 30)
    }
}
