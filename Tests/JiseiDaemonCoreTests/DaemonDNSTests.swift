import XCTest
@testable import JiseiDaemonCore
import JiseiEngine
import JiseiShared

/// L5 (system encrypted DNS left unblocked, mDNSResponder HUP) and W (very wide ranges warn).
final class DaemonDNSTests: XCTestCase {
    var dir: URL!
    var clock: FakeClock!
    var runner: FakeProcessRunner!
    var anchorRules = ""
    var killallExit: Int32 = 0
    var hostsURL: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("jisei-dns-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        hostsURL = dir.appendingPathComponent("hosts")
        try "127.0.0.1\tlocalhost\n".write(to: hostsURL, atomically: true, encoding: .utf8)
        clock = FakeClock()
        runner = FakeProcessRunner()
        runner.result = { [unowned self] path, args in
            if path == "/usr/bin/killall" { return ProcessResult(stderr: "No matching processes", exitCode: killallExit) }
            if args == ["-E"] { return ProcessResult(stderr: "Token : 42\n") }
            if args == ["-s", "info"] { return ProcessResult(stdout: "Status: Enabled\n") }
            if args.suffix(2) == ["-s", "rules"] { return ProcessResult(stdout: anchorRules) }
            if args.suffix(2) == ["-T", "show"] {
                return ProcessResult(stdout: (BlockPlan.tables(in: anchorRules).first { $0.name == args[args.count - 3] }?.members ?? []).joined(separator: "\n"))
            }
            if args.first == "-a", args.contains("-f"), !args.contains("-T"), let f = args.last, let t = try? String(contentsOfFile: f, encoding: .utf8) { anchorRules = t }
            if args.suffix(2) == ["-F", "all"] { anchorRules = "" }
            return ProcessResult()
        }
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func makeDaemon(dns: @escaping () -> SystemDNS = { SystemDNS(addresses: ["1.1.1.1", "1.0.0.1"], hostnames: ["cloudflare-dns.com"]) }) -> Daemon {
        Daemon(clock: clock, store: StateStore(paths: [dir.appendingPathComponent("a.json"), dir.appendingPathComponent("b.json")]),
               pf: PFController(anchor: "com.apple/jisei", runner: runner, tokenFile: dir.appendingPathComponent("token")),
               hosts: HostsController(path: hostsURL), resolver: FakeResolver(["a.invalid": ["192.0.2.1"]]), systemDNS: dns, log: { _ in })
    }
    func start(_ d: Daemon, _ e: [String] = ["a.invalid"], mode: Mode = .blocklist, enc: Bool = true) -> Response {
        d.handle(.startBlock(entries: e, mode: mode, options: Options(blockEncryptedDNS: enc), durationSeconds: 120))
    }
    func run(_ d: Daemon, seconds: Int) { for _ in 0..<seconds { clock.advance(1); d.tick() } }
    var hostsText: String { (try? String(contentsOf: hostsURL, encoding: .utf8)) ?? "" }
    var killalls: [[String]] { runner.calls.filter { $0.path == "/usr/bin/killall" }.map(\.args) }

    func testSystemDNSIsNotBlockedAndPreviewAndStatusSayWhy() {
        let d = makeDaemon()
        let note = "system encrypted DNS (1.1.1.1, 1.0.0.1) left unblocked so name resolution keeps working"
        let p = d.handle(.previewBlock(entries: ["a.invalid"], mode: .blocklist, options: Options(), durationSeconds: 120))
        XCTAssertTrue(p.warnings.contains(note), "\(p.warnings)")
        let r = start(d)
        XCTAssertTrue(r.ok && r.warnings.contains(note), "\(r.warnings)")
        XCTAssertFalse(anchorRules.contains("1.1.1.1") || anchorRules.contains("1.0.0.1"))
        XCTAssertTrue(anchorRules.contains("8.8.8.8"))
        XCTAssertFalse(hostsText.contains("cloudflare-dns.com"))
        XCTAssertTrue(hostsText.contains("dns.google"))
        run(d, seconds: 40)
        XCTAssertTrue(d.handle(.status).warnings.contains(note), "integrity pass keeps the notice")
        XCTAssertFalse(anchorRules.contains("1.1.1.1"), "integrity pass never re-adds them")
    }

    func testFailedReReadOfSystemDNSNeverStartsBlockingIt() {
        var cfg = SystemDNS(addresses: ["1.1.1.1"])
        let d = makeDaemon { cfg }
        XCTAssertTrue(start(d).ok)
        cfg = SystemDNS()
        run(d, seconds: 40)
        XCTAssertFalse(anchorRules.contains("1.1.1.1"))
    }

    func testNoNoticeWithoutSystemDNSOrWithBlockOff() {
        XCTAssertFalse(start(makeDaemon { SystemDNS() }).warnings.contains { $0.contains("system encrypted DNS") })
        let d = makeDaemon()
        let r = start(d, enc: false)
        XCTAssertFalse(r.warnings.contains { $0.contains("system encrypted DNS") })
    }

    func testMDNSResponderHUPWhenBlockEndsAndFailureNeverBlocksClear() {
        let d = makeDaemon()
        _ = start(d)
        killallExit = 1   // "No matching processes"
        run(d, seconds: 121)
        XCTAssertEqual(d.handle(.status).state, "none")
        XCTAssertEqual(anchorRules, "")
        XCTAssertTrue(killalls.contains(["-HUP", "mDNSResponder"]))
        let calls = runner.calls.count
        run(d, seconds: 3)
        XCTAssertEqual(runner.calls.count, calls, "a failed killall is not retried as a failed clear")
    }

    func testEmergencyExitAlsoSignalsMDNSResponder() {
        let d = makeDaemon()
        _ = d.handle(.startBlock(entries: ["a.invalid"], mode: .blocklist, options: Options(emergencyDelaySeconds: 60), durationSeconds: 600))
        XCTAssertTrue(killalls.isEmpty)
        _ = d.handle(.requestEmergencyExit)
        clock.advance(61)
        XCTAssertTrue(d.handle(.confirmEmergencyExit(phrase: Constants.emergencyPhrase)).ok)
        XCTAssertEqual(killalls, [["-HUP", "mDNSResponder"]])
    }

    func testWideRangesWarnInBlocklistModeOnly() {
        let d = makeDaemon { SystemDNS() }
        for (e, text) in [("0.0.0.0/0", "0.0.0.0/0 blocks the entire internet for the whole block; allowlist mode is the tool for blocking everything"),
                          ("::/0", "::/0 blocks the entire internet for the whole block; allowlist mode is the tool for blocking everything"),
                          ("10.0.0.0/7", "10.0.0.0/7 blocks a very wide range of the internet for the whole block; check it is what you meant"),
                          ("2001::/15", "2001::/15 blocks a very wide range of the internet for the whole block; check it is what you meant")] {
            let p = d.handle(.previewBlock(entries: [e], mode: .blocklist, options: Options(), durationSeconds: 120))
            XCTAssertTrue(p.ok && p.warnings.contains(text), "\(e): \(p.warnings)")
        }
        for e in ["10.0.0.0/8", "2001::/16", "192.0.2.0/24", "8.8.8.8"] {
            XCTAssertFalse(d.handle(.previewBlock(entries: [e], mode: .blocklist, options: Options(), durationSeconds: 120)).warnings.contains { $0.contains("blocks") }, e)
        }
        XCTAssertFalse(d.handle(.previewBlock(entries: ["0.0.0.0/0"], mode: .allowlist, options: Options(), durationSeconds: 120)).warnings.contains { $0.contains("blocks the entire") })
        let started = start(d, ["0.0.0.0/0"])
        XCTAssertTrue(started.ok && started.warnings.contains { $0.contains("blocks the entire internet") }, "start (and so `start --yes`) carries the warning")
        XCTAssertTrue(d.handle(.status).warnings.contains { $0.contains("blocks the entire internet") })
        _ = d.handle(.addEntries(["::/0"]))
        XCTAssertTrue(d.handle(.status).warnings.contains { $0.hasPrefix("::/0 ") }, "added entries warn too")
    }
}
