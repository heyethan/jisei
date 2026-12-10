import XCTest
@testable import JiseiEngine

final class PFControllerTests: XCTestCase {
    var dir: URL!
    var token: URL { dir.appendingPathComponent("token") }
    let rules = "# jisei ruleset\nblock return out proto tcp from any to 192.0.2.1\nblock return out proto udp from any to 192.0.2.1\n"

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("jisei-pf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func fake(enabled: Bool = true) -> FakeProcessRunner {
        let f = FakeProcessRunner()
        f.result = { _, args in
            if args == ["-E"] { return ProcessResult(stderr: "pf enabled\nToken : 123456\n") }
            if args == ["-s", "info"] { return ProcessResult(stdout: enabled ? "Status: Enabled for 0 days\n" : "Status: Disabled\n") }
            if args.suffix(2) == ["-s", "rules"] { return ProcessResult(stdout: "block return out proto tcp from any to 192.0.2.1\nblock return out proto udp from any to 192.0.2.1\n") }
            return ProcessResult()
        }
        return f
    }

    func assertSafe(_ f: FakeProcessRunner, file: StaticString = #filePath, line: UInt = #line) {
        for c in f.calls {
            XCTAssertFalse(c.args.contains("-d"), file: file, line: line)
            XCTAssertFalse(c.args.contains("states"), file: file, line: line)
            XCTAssertFalse(c.args.contains("/etc/pf.conf"), file: file, line: line)
        }
    }

    func testApplyThenClearSequence() throws {
        let f = fake()
        let pf = PFController(anchor: "com.apple/jisei", runner: f, tokenFile: token)
        try pf.apply(rules)
        let rf = pf.rulesFile.path
        XCTAssertEqual(f.calls.map(\.args), [["-n", "-a", "com.apple/jisei", "-f", rf], ["-a", "com.apple/jisei", "-f", rf], ["-E"]])
        XCTAssertEqual(try String(contentsOf: token, encoding: .utf8), "123456")
        XCTAssertEqual(try String(contentsOf: pf.rulesFile, encoding: .utf8), rules)
        try pf.clear()
        XCTAssertEqual(f.calls.suffix(2).map(\.args), [["-a", "com.apple/jisei", "-F", "all"], ["-X", "123456"]])
        XCTAssertFalse(FileManager.default.fileExists(atPath: token.path))
        assertSafe(f)
    }

    func testReapplyDoesNotEnableTwice() throws {
        let f = fake()
        let pf = PFController(anchor: "a", runner: f, tokenFile: token)
        try pf.apply(rules)
        try pf.apply(rules)
        XCTAssertEqual(f.calls.filter { $0.args == ["-E"] }.count, 1)
        assertSafe(f)
    }

    func testReapplyReEnablesWhenPfWasDisabled() throws {
        let f = fake(enabled: false)
        let pf = PFController(anchor: "a", runner: f, tokenFile: token)
        try pf.apply(rules)
        try pf.apply(rules)
        XCTAssertEqual(f.calls.filter { $0.args == ["-E"] }.count, 2)
    }

    func testDryRunFailureLoadsNothing() throws {
        let f = FakeProcessRunner()
        f.result = { _, args in args.first == "-n" ? ProcessResult(stderr: "syntax error", exitCode: 1) : ProcessResult() }
        let pf = PFController(anchor: "a", runner: f, tokenFile: token)
        XCTAssertThrowsError(try pf.apply(rules)) { XCTAssertEqual($0 as? PFError, .dryRunFailed("syntax error")) }
        XCTAssertEqual(f.calls.count, 1)
    }

    func testVerify() throws {
        let pf = PFController(anchor: "a", runner: fake(), tokenFile: token)
        XCTAssertTrue(try pf.verify(rules))
        XCTAssertFalse(try PFController(anchor: "a", runner: fake(enabled: false), tokenFile: token).verify(rules))
        let f = fake()
        f.result = { _, args in args == ["-s", "info"] ? ProcessResult(stdout: "Status: Enabled") : ProcessResult() }
        XCTAssertFalse(try PFController(anchor: "a", runner: f, tokenFile: token).verify(rules), "anchor flushed")
    }

    func testClearWithoutTokenOnlyFlushes() throws {
        let f = fake()
        try PFController(anchor: "a", runner: f, tokenFile: token).clear()
        XCTAssertEqual(f.calls.map(\.args), [["-a", "a", "-F", "all"]])
    }

    func testParseToken() {
        XCTAssertEqual(PFController.parseToken("x\nToken : 42\n"), "42")
        XCTAssertNil(PFController.parseToken("Token : ; rm"))
        XCTAssertNil(PFController.parseToken(""))
    }
}
