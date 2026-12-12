import XCTest
@testable import JiseiDaemonCore
import JiseiEngine
import JiseiShared

/// pfctl model: tables persist across `-f` loads (existing members stay, new ones are added) unless replaced or flushed.
final class FakePfctl {
    var tables: [String: Set<String>] = [:]
    var rules = ""
    var enabled = true
    var calls: [[String]] = []

    func run(_ args: [String]) -> ProcessResult {
        calls.append(args)
        if args == ["-E"] { enabled = true; return ProcessResult(stderr: "Token : 42\n") }
        if args == ["-s", "info"] { return ProcessResult(stdout: enabled ? "Status: Enabled\n" : "Status: Disabled\n") }
        if args.suffix(2) == ["-s", "rules"] { return ProcessResult(stdout: rules.split(separator: "\n").filter { !$0.hasPrefix("table") && !$0.hasPrefix("#") }.joined(separator: "\n") + "\n") }
        if args.suffix(2) == ["-F", "all"] { rules = ""; tables = [:]; return ProcessResult() }
        if args.suffix(2) == ["-T", "show"] {
            guard let t = tables[args[args.count - 3]] else { return ProcessResult(stderr: "pfctl: Table does not exist.", exitCode: 1) }
            return ProcessResult(stdout: t.sorted().map { "   " + $0 + "\n" }.joined())
        }
        if args.contains("-T"), args.contains("replace"), let f = args.last, let t = try? String(contentsOfFile: f, encoding: .utf8) {
            tables[args[args.count - 5]] = Set(t.split(separator: "\n").map(String.init)); return ProcessResult()
        }
        if args.contains("-f"), !args.contains("-n"), !args.contains("-T"), let f = args.last, let t = try? String(contentsOfFile: f, encoding: .utf8) {
            rules = t
            for x in BlockPlan.tables(in: t) { tables[x.name, default: []].formUnion(x.members) }
        }
        return ProcessResult()
    }
}

final class PFTablePersistenceTests: XCTestCase {
    var dir: URL!
    let pfctl = FakePfctl()
    var runner: FakeProcessRunner!
    final class Box: Resolver { var t: [String: [String]]; init(_ t: [String: [String]]) { self.t = t }; func resolve(_ h: String) -> [String] { t[h] ?? [] } }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("jisei-pft-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        runner = FakeProcessRunner()
        runner.result = { [unowned self] _, args in pfctl.run(args) }
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func planRules(_ ips: [String]) -> String { "# jisei ruleset\ntable <jisei_p443> persist { \(ips.joined(separator: ", ")) }\nblock return out proto { tcp udp } from any to <jisei_p443> port 443\n" }

    func testApplyReplacesStaleTableMembers() throws {
        let pf = PFController(anchor: "com.apple/jisei", runner: runner, tokenFile: dir.appendingPathComponent("token"))
        try pf.apply(planRules(["192.0.2.1", "192.0.2.2", "2001:db8::1"]))
        try pf.apply(planRules(["192.0.2.1"]))          // plan shrank (resume re-plans from original entries)
        XCTAssertNil(try pf.diagnose(planRules(["192.0.2.1"])))
        XCTAssertEqual(pfctl.tables["jisei_p443"], ["192.0.2.1"])
    }

    func testDiagnoseNamesTheDifference() throws {
        let pf = PFController(anchor: "a", runner: runner, tokenFile: dir.appendingPathComponent("token"))
        try pf.apply(planRules(["192.0.2.1"]))
        pfctl.tables["jisei_p443"] = ["192.0.2.9", "192.0.2.1", "192.0.2.8", "192.0.2.7", "192.0.2.6"]
        let why = try XCTUnwrap(try pf.diagnose(planRules(["192.0.2.1", "192.0.2.2"])))
        XCTAssertTrue(why.contains("<jisei_p443>") && why.contains("missing 1 [192.0.2.2]") && why.contains("extra 4 [192.0.2.6, 192.0.2.7, 192.0.2.8]"), why)
        pfctl.enabled = false
        XCTAssertEqual(try pf.diagnose(planRules([])), "pf is not enabled")
        pfctl.enabled = true; pfctl.rules = ""
        XCTAssertEqual(try pf.diagnose(planRules([])), "anchor has no rules")
    }

    /// Live bug: a grown plan was loaded, the daemon restarted and re-planned from the original entries, and verify then failed on every tick.
    func testResumeAfterGrowthDoesNotLoopOnIntegrityFailure() {
        let clock = FakeClock(), store = StateStore(paths: [dir.appendingPathComponent("a.json"), dir.appendingPathComponent("b.json")])
        let hosts = dir.appendingPathComponent("hosts"); try? "127.0.0.1\tlocalhost\n".write(to: hosts, atomically: true, encoding: .utf8)
        var logs: [String] = []
        let box = Box(["a.invalid": ["192.0.2.1"]])
        func make() -> Daemon {
            Daemon(clock: clock, store: store, pf: PFController(anchor: "com.apple/jisei", runner: runner, tokenFile: dir.appendingPathComponent("token")),
                   hosts: HostsController(path: hosts), resolver: box, log: { logs.append($0) })
        }
        let d = make()
        XCTAssertTrue(d.handle(.startBlock(entries: ["a.invalid"], mode: .blocklist, options: Options(), durationSeconds: 3600)).ok)
        box.t = ["a.invalid": ["192.0.2.1", "192.0.2.99"]]
        for _ in 0..<16 { clock.advance(1); d.tick() }
        XCTAssertTrue(logs.contains { $0.contains("addresses changed") })
        box.t = ["a.invalid": ["192.0.2.1"]]
        let d2 = make(); d2.start()
        logs = []
        for _ in 0..<64 { clock.advance(1); d2.tick() }
        XCTAssertFalse(logs.contains { $0.contains("missing or altered") }, logs.joined(separator: "\n"))
    }
}
