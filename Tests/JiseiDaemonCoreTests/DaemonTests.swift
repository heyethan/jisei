import XCTest
@testable import JiseiDaemonCore
import JiseiEngine
import JiseiShared

final class DaemonTests: XCTestCase {
    var dir: URL!
    var clock: FakeClock!
    var runner: FakeProcessRunner!
    var store: StateStore!
    var hostsURL: URL!
    var logs: [String] = []
    var anchorRules = ""      // what the fake pfctl reports for the anchor
    var pfEnabled = true
    var mark = 0
    let entries = ["a.invalid", "b.invalid"]
    let resolver = FakeResolver(["a.invalid": ["192.0.2.1"], "b.invalid": ["192.0.2.2"]])

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("jisei-daemon-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        hostsURL = dir.appendingPathComponent("hosts")
        try "127.0.0.1\tlocalhost\n".write(to: hostsURL, atomically: true, encoding: .utf8)
        store = StateStore(paths: [dir.appendingPathComponent("a.json"), dir.appendingPathComponent("b.json")])
        clock = FakeClock()
        runner = FakeProcessRunner()
        runner.result = { [unowned self] _, args in
            if args == ["-E"] { return ProcessResult(stderr: "Token : 42\n") }
            if args == ["-s", "info"] { return ProcessResult(stdout: pfEnabled ? "Status: Enabled\n" : "Status: Disabled\n") }
            if args.suffix(2) == ["-s", "rules"] { return ProcessResult(stdout: anchorRules) }
            if args.suffix(2) == ["-T", "show"] {   // pfctl -a <anchor> -t <name> -T show
                let t = BlockPlan.tables(in: anchorRules).first { $0.name == args[args.count - 3] }
                return ProcessResult(stdout: (t?.members ?? []).map { "   " + $0 + "\n" }.joined())
            }
            if args.first == "-a", args.contains("-f"), !args.contains("-T"), let f = args.last, let t = try? String(contentsOfFile: f, encoding: .utf8) { anchorRules = t }
            if args.suffix(2) == ["-F", "all"] { anchorRules = "" }
            return ProcessResult()
        }
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func testStatusCarriesBypassWarningsFromIntegrityPass() {
        var found: [String] = []
        let d = Daemon(clock: clock, store: store,
                       pf: PFController(anchor: "com.apple/jisei", runner: runner, tokenFile: dir.appendingPathComponent("token")),
                       hosts: HostsController(path: hostsURL), resolver: resolver, bypassCheck: { found }, log: { [unowned self] in logs.append($0) })
        XCTAssertTrue(start(d).ok)
        XCTAssertEqual(d.handle(.status).warnings, [])
        found = ["VPN connected (Test VPN)"]
        run(d, seconds: 16)   // one 15 s integrity pass
        XCTAssertEqual(d.handle(.status).warnings, ["VPN connected (Test VPN)"])
        found = []
        run(d, seconds: 16)
        XCTAssertEqual(d.handle(.status).warnings, [])
    }

    func makeDaemon(resolver r: Resolver? = nil, calendar: Calendar = .current) -> Daemon {
        Daemon(clock: clock, store: store,
               pf: PFController(anchor: "com.apple/jisei", runner: runner, tokenFile: dir.appendingPathComponent("token")),
               hosts: HostsController(path: hostsURL), resolver: r ?? resolver, calendar: calendar, log: { [unowned self] in logs.append($0) })
    }
    func start(_ d: Daemon, duration: Int = 600, mode: Mode = .blocklist, delay: Int? = nil, entries e: [String]? = nil) -> Response {
        d.handle(.startBlock(entries: e ?? entries, mode: mode, options: Options(emergencyDelaySeconds: delay), durationSeconds: duration))
    }
    func run(_ d: Daemon, seconds: Int) { for _ in 0..<seconds { clock.advance(1); d.tick() } }
    var hostsText: String { (try? String(contentsOf: hostsURL, encoding: .utf8)) ?? "" }
    var stateFilesExist: Bool { store.paths.contains { FileManager.default.fileExists(atPath: $0.path) } }

    func testStartStatusTickToEndClearsRules() {
        let d = makeDaemon()
        let r = start(d, duration: 120)
        XCTAssertTrue(r.ok, r.error ?? "")
        XCTAssertEqual(d.handle(.status).state, "active")
        XCTAssertTrue(hostsText.contains("a.invalid"))
        XCTAssertTrue(anchorRules.contains("192.0.2.1"))
        run(d, seconds: 119)
        XCTAssertEqual(d.handle(.status).state, "active")
        run(d, seconds: 2)
        XCTAssertEqual(d.handle(.status).state, "none")
        XCTAssertEqual(anchorRules, "")
        XCTAssertEqual(hostsText, "127.0.0.1\tlocalhost\n")
        XCTAssertTrue(runner.calls.contains { $0.args == ["-X", "42"] }, "token released")
        XCTAssertFalse(stateFilesExist)
    }

    func testStartValidation() {
        let d = makeDaemon()
        XCTAssertFalse(start(d, duration: 30).ok)
        XCTAssertFalse(start(d, duration: 90_000).ok)
        XCTAssertFalse(start(d, delay: 10).ok)
        XCTAssertFalse(start(d, entries: []).ok)
        XCTAssertFalse(start(d, entries: ["bad host!"]).ok)
        XCTAssertFalse(start(d, entries: ["*"]).ok)
        XCTAssertEqual(d.handle(.status).state, "none")
        XCTAssertTrue(runner.calls.isEmpty, "rejects touch nothing")
        XCTAssertTrue(start(d).ok)
        XCTAssertFalse(start(d).ok, "second start refused")
    }

    func testExtendOnlyIncreases_regression85() {
        let d = makeDaemon()
        _ = start(d, duration: 600)
        let before = store.load()
        for bad in [0, -300, -1] {
            let r = d.handle(.extendBlock(seconds: bad))
            XCTAssertFalse(r.ok); XCTAssertNotNil(r.error)
        }
        XCTAssertFalse(d.handle(.extendBlock(seconds: 86_400)).ok, "600 + 86400 exceeds the cap")
        XCTAssertEqual(store.load(), before, "rejects leave state unchanged")
        let ok = d.handle(.extendBlock(seconds: 600))
        XCTAssertTrue(ok.ok)
        XCTAssertEqual(ok.remainingSeconds ?? 0, 1200, accuracy: 1)
        XCTAssertTrue(d.handle(.extendBlock(seconds: 86_400 - 1200)).ok, "exactly the cap is allowed")
        XCTAssertFalse(d.handle(.extendBlock(seconds: 1)).ok)
        XCTAssertFalse(makeDaemon().handle(.extendBlock(seconds: 60)).ok, "no block, no extend")
    }

    func testAddEntries() {
        let d = makeDaemon(resolver: FakeResolver(["a.invalid": ["192.0.2.1"], "b.invalid": ["192.0.2.2"], "c.invalid": ["192.0.2.3"]]))
        _ = start(d)
        let r = d.handle(.addEntries(["c.invalid", "a.invalid", "bad host!"]))
        XCTAssertFalse(r.ok, "any bad entry rejects the whole add")
        XCTAssertFalse(anchorRules.contains("192.0.2.3"))
        let ok = d.handle(.addEntries(["c.invalid", "a.invalid"]))
        XCTAssertTrue(ok.ok); XCTAssertEqual(ok.entryCount, 3)
        XCTAssertTrue(anchorRules.contains("192.0.2.3")); XCTAssertTrue(hostsText.contains("c.invalid"))
        // persisted: a rebooted daemon knows all three
        let d2 = makeDaemon(resolver: FakeResolver(["c.invalid": ["192.0.2.3"], "a.invalid": ["192.0.2.1"], "b.invalid": ["192.0.2.2"]]))
        d2.start()
        XCTAssertEqual(d2.handle(.status).entryCount, 3)
    }

    func testStatusCarriesActiveEntriesAndRoundTrips() throws {
        let d = makeDaemon(resolver: FakeResolver(["a.invalid": ["192.0.2.1"], "b.invalid": ["192.0.2.2"]]))
        XCTAssertNil(d.handle(.status).entries, "idle: no entries")
        _ = start(d)
        let st = d.handle(.status)
        XCTAssertEqual(st.entries?.count, st.entryCount)
        XCTAssertTrue(st.entries?.isEmpty == false)
        let back = try JSONDecoder().decode(Response.self, from: JSONEncoder().encode(st))
        XCTAssertEqual(back, st)
        XCTAssertEqual(back.entries, st.entries)
        // older daemon: JSON without "entries" still decodes
        let old = Data(#"{"ok":true,"state":"active","entryCount":2}"#.utf8)
        let r = try JSONDecoder().decode(Response.self, from: old)
        XCTAssertNil(r.entries); XCTAssertEqual(r.entryCount, 2)
    }

    func testAddEntriesRefusedInAllowlistAndWithoutBlock() {
        let d = makeDaemon()
        XCTAssertFalse(d.handle(.addEntries(["a.invalid"])).ok)
        _ = start(d, mode: .allowlist)
        XCTAssertFalse(d.handle(.addEntries(["c.invalid"])).ok)
    }

    func testEmergencyExitFlow() {
        let d = makeDaemon()
        _ = start(d, duration: 7200, delay: 600)
        XCTAssertFalse(d.handle(.confirmEmergencyExit(phrase: Constants.emergencyPhrase)).ok, "not requested")
        let req = d.handle(.requestEmergencyExit)
        XCTAssertEqual(req.emergencyReadyInSeconds ?? 0, 600, accuracy: 1)
        run(d, seconds: 300)
        XCTAssertNotNil(d.handle(.requestEmergencyExit).emergencyReadyInSeconds)
        XCTAssertEqual(d.handle(.requestEmergencyExit).emergencyReadyInSeconds ?? 0, 300, accuracy: 2, "asking again does not restart the countdown")
        let early = d.handle(.confirmEmergencyExit(phrase: Constants.emergencyPhrase))
        XCTAssertFalse(early.ok); XCTAssertTrue(early.error!.contains("too early"))
        run(d, seconds: 301)
        XCTAssertFalse(d.handle(.confirmEmergencyExit(phrase: "i am ending this block")).ok, "wrong phrase")
        XCTAssertEqual(d.handle(.status).state, "active")
        XCTAssertTrue(d.handle(.confirmEmergencyExit(phrase: Constants.emergencyPhrase)).ok)
        XCTAssertEqual(d.handle(.status).state, "none")
        XCTAssertEqual(anchorRules, ""); XCTAssertFalse(hostsText.contains("invalid"))
    }

    func testIntegrityReappliesPfAndHosts() {
        let d = makeDaemon()
        _ = start(d)
        mark = runner.calls.count
        anchorRules = ""                                   // someone flushed the anchor
        run(d, seconds: 14)
        XCTAssertFalse(runner.calls.dropFirst(mark).contains { $0.args.contains("-f") }, "no integrity pass before 15 s")
        run(d, seconds: 2)
        XCTAssertTrue(anchorRules.contains("192.0.2.1"), "pf re-applied")
        try? "127.0.0.1\tlocalhost\n".write(to: hostsURL, atomically: true, encoding: .utf8)   // hosts edited
        run(d, seconds: 15)
        XCTAssertTrue(hostsText.contains("a.invalid"), "hosts re-applied")
        XCTAssertTrue(hostsText.hasPrefix("127.0.0.1\tlocalhost\n"))
    }

    func testReResolveOnlyChangesWhenPlanChanges() {
        var table = ["a.invalid": ["192.0.2.1"], "b.invalid": ["192.0.2.2"]]
        final class Box: Resolver { var t: [String: [String]]; init(_ t: [String: [String]]) { self.t = t }; func resolve(_ h: String) -> [String] { t[h] ?? [] } }
        let box = Box(table)
        let d = makeDaemon(resolver: box)
        _ = start(d)
        mark = runner.calls.count
        run(d, seconds: 15)
        XCTAssertFalse(runner.calls.dropFirst(mark).contains { $0.args.contains("-f") }, "unchanged plan: no re-apply")
        table["a.invalid"] = ["192.0.2.1", "192.0.2.99"]; box.t = table
        run(d, seconds: 15)
        XCTAssertTrue(anchorRules.contains("192.0.2.99"))
        box.t = [:]                                        // offline: lookups fail
        run(d, seconds: 15)
        XCTAssertTrue(anchorRules.contains("192.0.2.99") && anchorRules.contains("192.0.2.1"), "failed lookup never shrinks the plan")
    }

    func testRebootReappliesFromPersistedPlan() {
        let d = makeDaemon()
        _ = start(d, duration: 600)
        run(d, seconds: 100)
        anchorRules = ""; try? "127.0.0.1\tlocalhost\n".write(to: hostsURL, atomically: true, encoding: .utf8)   // reboot wipes pf
        clock.reboot(offFor: 20)
        let d2 = makeDaemon()
        d2.start()
        XCTAssertTrue(anchorRules.contains("192.0.2.2")); XCTAssertTrue(hostsText.contains("b.invalid"))
        let st = d2.handle(.status)
        XCTAssertEqual(st.state, "active")
        XCTAssertEqual(st.remainingSeconds ?? 0, 500, accuracy: 2, "off time is not credited")
    }

    func testStateFilesDeletedWhileRunningAreRewritten() {
        let d = makeDaemon()
        _ = start(d, duration: 600)
        run(d, seconds: 10)
        for p in store.paths { try? FileManager.default.removeItem(at: p) }
        run(d, seconds: 1)
        XCTAssertTrue(stateFilesExist)
        XCTAssertEqual(d.handle(.status).remainingSeconds ?? 0, 589, accuracy: 3)
        for p in store.paths { try? Data("garbage".utf8).write(to: p) }
        run(d, seconds: 1)
        XCTAssertEqual(d.handle(.status).state, "active")
        if case .state = store.load() {} else { XCTFail("state readable again") }
    }

    func testExpiredStateAtStartupClears() {
        _ = start(makeDaemon(), duration: 60)
        clock.advance(61)                                  // daemon was down while the block ran out
        anchorRules = "block return out proto tcp from any to 192.0.2.1\n"
        let d2 = makeDaemon()
        d2.start()
        XCTAssertEqual(anchorRules, "")
        XCTAssertFalse(hostsText.contains("invalid"))
        XCTAssertFalse(stateFilesExist)
    }

    func testNoStateAtStartupClearsStaleRules() {
        try? "127.0.0.1\tlocalhost\n# BEGIN JISEI\n0.0.0.0\tx.invalid\n# END JISEI\n".write(to: hostsURL, atomically: true, encoding: .utf8)
        anchorRules = "block return out proto tcp from any to 192.0.2.1\n"
        let d = makeDaemon(); d.start()
        XCTAssertEqual(anchorRules, ""); XCTAssertEqual(hostsText, "127.0.0.1\tlocalhost\n")
    }

    func testUnreadableStateAtStartupFailsOpen() {
        let d = makeDaemon(); _ = start(d)
        for p in store.paths { try? Data("garbage".utf8).write(to: p) }
        let d2 = makeDaemon(); d2.start()
        XCTAssertEqual(anchorRules, ""); XCTAssertEqual(d2.handle(.status).state, "none")
        XCTAssertTrue(logs.contains { $0.contains("failing open") })
    }

    // MARK: P1.9

    var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    /// 2027-01-15 is a Friday (weekday 6).
    func friday(_ h: Int, _ m: Int, _ s: Int = 0) -> Date { utc.date(from: DateComponents(timeZone: utc.timeZone, year: 2027, month: 1, day: 15, hour: h, minute: m, second: s))! }
    func sched(_ name: String = "work", days: [Int] = [6], at: String = "09:00", duration: Int = 600) -> Schedule {
        Schedule(name: name, weekdays: days, start: at, durationSeconds: duration, entries: ["c.invalid"], mode: .blocklist, options: Options())
    }

    func testPreviewReportsCountsAndAppliesNothing() {
        let d = makeDaemon()
        let r = d.handle(.previewBlock(entries: entries, mode: .blocklist, options: Options(strictness: .gentle), durationSeconds: 600))
        XCTAssertTrue(r.ok, r.error ?? "")
        XCTAssertEqual(r.state, "preview")
        XCTAssertEqual(r.entryCount, 2)
        XCTAssertEqual(r.mode, .blocklist)
        XCTAssertEqual(r.strictness, .gentle)
        XCTAssertEqual(r.endsAt ?? 0, clock.wall.timeIntervalSince1970 + 600, accuracy: 0.5)
        XCTAssertGreaterThan(r.pfRuleCount ?? 0, 0)
        XCTAssertGreaterThan(r.hostsLineCount ?? 0, 0)
        XCTAssertTrue(runner.calls.isEmpty, "no pfctl call")
        XCTAssertEqual(hostsText, "127.0.0.1\tlocalhost\n")
        XCTAssertFalse(stateFilesExist)
        XCTAssertEqual(d.handle(.status).state, "none")
        XCTAssertFalse(d.handle(.previewBlock(entries: ["bad host!"], mode: .blocklist, options: Options(), durationSeconds: 600)).ok)
        XCTAssertFalse(d.handle(.previewBlock(entries: entries, mode: .blocklist, options: Options(), durationSeconds: 5)).ok)
        _ = start(d)
        XCTAssertFalse(d.handle(.previewBlock(entries: entries, mode: .blocklist, options: Options(), durationSeconds: 600)).ok, "refused while active")
    }

    func testStatusShowsEndTimeAndStrictness() {
        let d = makeDaemon()
        _ = d.handle(.startBlock(entries: entries, mode: .blocklist, options: Options(strictness: .gentle), durationSeconds: 600))
        let s = d.handle(.status)
        XCTAssertEqual(s.endsAt ?? 0, clock.wall.timeIntervalSince1970 + 600, accuracy: 1)
        XCTAssertEqual(s.strictness, .gentle)
    }

    func testGentleStrictnessEmergencyDelayIsTwoMinutes() {
        let d = makeDaemon()
        _ = d.handle(.startBlock(entries: entries, mode: .blocklist, options: Options(strictness: .gentle), durationSeconds: 600))
        XCTAssertEqual(d.handle(.requestEmergencyExit).emergencyReadyInSeconds ?? 0, 120, accuracy: 1)
        XCTAssertFalse(d.handle(.confirmEmergencyExit(phrase: Constants.emergencyPhrase)).ok, "too early")
        run(d, seconds: 121)
        XCTAssertFalse(d.handle(.confirmEmergencyExit(phrase: "wrong")).ok, "phrase still required")
        XCTAssertTrue(d.handle(.confirmEmergencyExit(phrase: Constants.emergencyPhrase)).ok)
    }

    func testRequestsRoundTripAndRejectUnknownFields() throws {
        let s = sched()
        for r: Request in [.previewBlock(entries: ["a.invalid"], mode: .allowlist, options: Options(strictness: .gentle), durationSeconds: 60),
                           .addSchedule(s), .listSchedules, .removeSchedule(name: "work")] {
            XCTAssertEqual(try JSONDecoder().decode(Request.self, from: JSONEncoder().encode(r)), r)
        }
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Request.addSchedule(s))) as! [String: Any]
        json["extra"] = 1
        XCTAssertThrowsError(try JSONDecoder().decode(Request.self, from: JSONSerialization.data(withJSONObject: json)))
        XCTAssertThrowsError(try JSONDecoder().decode(Request.self, from: Data(#"{"op":"listSchedules","x":1}"#.utf8)))
    }

    func testScheduleFiresAtStartOnListedWeekdayOnly() {
        clock = FakeClock(wall: friday(8, 59, 50))
        let d = makeDaemon(calendar: utc)
        XCTAssertTrue(d.handle(.addSchedule(sched())).ok)
        run(d, seconds: 5)
        XCTAssertEqual(d.handle(.status).state, "none", "before the start time")
        run(d, seconds: 6)
        let s = d.handle(.status)
        XCTAssertEqual(s.state, "active")
        XCTAssertEqual(s.remainingSeconds ?? 0, 599, accuracy: 2)
        XCTAssertEqual(s.entryCount, 1)
        run(d, seconds: 600)
        XCTAssertEqual(d.handle(.status).state, "none", "ends after its duration and does not refire")

        clock = FakeClock(wall: friday(8, 59, 50))
        store = StateStore(paths: [dir.appendingPathComponent("o/x.json"), dir.appendingPathComponent("o/y.json")])
        try? FileManager.default.createDirectory(at: dir.appendingPathComponent("o"), withIntermediateDirectories: true)
        let other = makeDaemon(calendar: utc)
        XCTAssertTrue(other.handle(.addSchedule(sched("mon", days: [2, 3]))).ok)   // Mon, Tue
        run(other, seconds: 120)
        XCTAssertEqual(other.handle(.status).state, "none")
    }

    /// Regression (live test 2026-12-10): a 60 s schedule never fired, because it had < 60 s left on any tick after it opened.
    func testOneMinuteScheduleFires() {
        clock = FakeClock(wall: friday(8, 59, 58).addingTimeInterval(0.5))   // real ticks land mid-second
        let d = makeDaemon(calendar: utc)
        XCTAssertTrue(d.handle(.addSchedule(sched(duration: 60))).ok)
        run(d, seconds: 4)
        XCTAssertEqual(d.handle(.status).state, "active")
        run(d, seconds: 62)
        XCTAssertEqual(d.handle(.status).state, "none")
    }

    func testScheduleStartsMidWindowAfterRestartAndPersists() {
        clock = FakeClock(wall: friday(8, 0))
        XCTAssertTrue(makeDaemon(calendar: utc).handle(.addSchedule(sched(duration: 3600))).ok)
        clock.advance(80 * 60)   // daemon was down; it comes back at 09:20, inside the 09:00-10:00 window
        let d = makeDaemon(calendar: utc)
        XCTAssertEqual(d.handle(.listSchedules).schedules.count, 1, "persisted")
        d.start()
        d.tick()
        let s = d.handle(.status)
        XCTAssertEqual(s.state, "active")
        XCTAssertEqual(s.remainingSeconds ?? 0, 2400, accuracy: 2)
    }

    func testScheduleNotFiredWhileBlockActiveAndRemoveRefused() {
        clock = FakeClock(wall: friday(8, 59, 50))
        let d = makeDaemon(calendar: utc)
        XCTAssertTrue(d.handle(.addSchedule(sched())).ok)
        XCTAssertTrue(start(d, duration: 3000).ok)
        run(d, seconds: 20)
        XCTAssertEqual(d.handle(.status).entryCount, 2, "still the manual block")
        XCTAssertFalse(d.handle(.removeSchedule(name: "work")).ok)
        XCTAssertFalse(d.handle(.addSchedule(sched(duration: 60))).ok, "editing refused")
        XCTAssertTrue(d.handle(.addSchedule(sched("extra", days: [1]))).ok, "adding is allowed")
        XCTAssertEqual(d.handle(.listSchedules).schedules.count, 2)
        run(d, seconds: 3001)   // manual block over; the 10 min window is long past
        XCTAssertEqual(d.handle(.status).state, "none")
        XCTAssertTrue(d.handle(.removeSchedule(name: "work")).ok)
        XCTAssertEqual(d.handle(.listSchedules).schedules.map(\.name), ["extra"])
        XCTAssertFalse(d.handle(.removeSchedule(name: "work")).ok)
    }

    func testScheduleValidation() {
        let d = makeDaemon(calendar: utc)
        for bad in [sched("bad/name"), sched(days: []), sched(days: [8]), sched(at: "9:00"), sched(at: "25:00"), sched(duration: 10)] {
            XCTAssertFalse(d.handle(.addSchedule(bad)).ok)
        }
        var badEntry = sched(); badEntry.entries = ["bad host!"]
        XCTAssertFalse(d.handle(.addSchedule(badEntry)).ok)
        XCTAssertEqual(d.handle(.listSchedules).schedules, [])
    }
}
