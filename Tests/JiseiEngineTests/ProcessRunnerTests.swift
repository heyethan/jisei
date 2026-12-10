import XCTest
@testable import JiseiEngine

final class ProcessRunnerTests: XCTestCase {
    func testEcho() throws {
        let r = try SystemProcessRunner().run("/bin/echo", ["hello"], timeout: 5)
        XCTAssertEqual(r, ProcessResult(stdout: "hello\n", stderr: "", exitCode: 0, timedOut: false))
    }

    func testNonzeroExit() throws {
        let r = try SystemProcessRunner().run("/usr/bin/false", [], timeout: 5)
        XCTAssertEqual(r.exitCode, 1)
        XCTAssertFalse(r.timedOut)
    }

    func testTimeout() throws {
        let start = Date()
        let r = try SystemProcessRunner().run("/bin/sleep", ["30"], timeout: 0.3)
        XCTAssertTrue(r.timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testFakeRecordsCalls() throws {
        let f = FakeProcessRunner()
        _ = try f.run("/sbin/pfctl", ["-n"], timeout: 1)
        XCTAssertEqual(f.calls.count, 1)
        XCTAssertEqual(f.calls[0].args, ["-n"])
    }
}
