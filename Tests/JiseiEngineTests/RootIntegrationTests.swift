import XCTest
@testable import JiseiEngine

/// Needs root and a live pf. Run: JISEI_ROOT_TESTS=1 sudo -E swift test --filter RootIntegrationTests
final class RootIntegrationTests: XCTestCase {
    func connectsToLoopback(port: UInt16) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET); a.sin_port = port.bigEndian; a.sin_addr.s_addr = inet_addr("127.0.0.1")
        return withUnsafePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
        }
    }

    func testBlockLoopbackPortThenClear() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["JISEI_ROOT_TESTS"] == "1", "set JISEI_ROOT_TESTS=1 and run as root")
        try XCTSkipUnless(getuid() == 0, "needs root")
        let id = UUID().uuidString.lowercased()

        // D8: register the detached expiry BEFORE any change. Token file name matches pf-recover.sh's glob.
        let expiry = Process()
        expiry.executableURL = URL(fileURLWithPath: "/bin/bash")
        expiry.arguments = ["-c", "nohup bash -c 'sleep 60; /Users/Ethan/jisei/Tools/pf-recover.sh' >/dev/null 2>&1 &"]
        try expiry.run(); expiry.waitUntilExit()

        // Listening socket on an ephemeral loopback port.
        let ls = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(ls) }
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET); a.sin_addr.s_addr = inet_addr("127.0.0.1")
        _ = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(ls, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        listen(ls, 8)
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(ls, $0, &len) } }
        let port = UInt16(bigEndian: a.sin_port)

        let tokenFile = URL(fileURLWithPath: "/var/run/jisei-test-pf-token.\(id)")
        let pf = PFController(anchor: "com.apple/jisei.test.\(id)", runner: SystemProcessRunner(), tokenFile: tokenFile)
        let plan = BlockPlanner(resolver: FakeResolver()).plan(
            entries: try BlockEntry.parseAll(["127.0.0.1:\(port)"]), mode: .blocklist,
            options: PlanOptions(allowLocalNetworks: false, includeCommonSubdomains: false))
        defer { try? pf.clear() }

        XCTAssertTrue(connectsToLoopback(port: port), "baseline")
        try pf.apply(plan.pfRules)
        XCTAssertFalse(connectsToLoopback(port: port), "blocked")
        let shown = try SystemProcessRunner().run("/sbin/pfctl", ["-a", pf.anchor, "-s", "rules"], timeout: 10).stdout
        let info = try SystemProcessRunner().run("/sbin/pfctl", ["-s", "info"], timeout: 10).stdout.prefix(40)
        XCTAssertTrue(try pf.verify(plan.pfRules), "planned:\n\(plan.pfRules)\npfctl -sr:\n\(shown)\ninfo: \(info)")
        // flushed externally -> verify must notice
        _ = try SystemProcessRunner().run("/sbin/pfctl", ["-a", pf.anchor, "-F", "all"], timeout: 10)
        XCTAssertFalse(try pf.verify(plan.pfRules))
        try pf.apply(plan.pfRules)
        XCTAssertFalse(connectsToLoopback(port: port), "re-applied")
        try pf.clear()
        XCTAssertTrue(connectsToLoopback(port: port), "cleared")
    }
}
