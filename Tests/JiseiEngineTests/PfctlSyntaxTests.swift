import XCTest
@testable import JiseiEngine

// Feeds every full plan shape (incl. Google/Facebook CIDR tables) to real `pfctl -n` (parse only, loads nothing).
final class PfctlSyntaxTests: XCTestCase {
    func testAllPlansParseWithRealPfctl() throws {
        guard FileManager.default.isExecutableFile(atPath: "/sbin/pfctl") else { throw XCTSkip("no pfctl") }
        let resolver = FakeResolver(["example.invalid": ["192.0.2.10", "2001:db8::10"]])
        let entries = try BlockEntry.parseAll(["example.invalid", "*.wild.invalid", "google.com", "192.0.2.0/24",
                                               "2001:db8::/32", "192.0.2.5:443", "[2001:db8::5]:443", "*:8080"])
        for mode in [BlockMode.blocklist, .allowlist] {
            for local in [false, true] {
                for common in [false, true] {
                  for enc in [false, true] {
                    let rules = BlockPlanner(resolver: resolver).plan(entries: entries, mode: mode,
                        options: PlanOptions(allowLocalNetworks: local, includeCommonSubdomains: common,
                                             blockEncryptedDNS: enc, blockVPNSites: enc)).pfRules
                    let file = FileManager.default.temporaryDirectory.appendingPathComponent("jisei-dryrun-\(UUID()).conf")
                    try rules.write(to: file, atomically: true, encoding: .utf8)
                    defer { try? FileManager.default.removeItem(at: file) }
                    let r = try SystemProcessRunner().run("/sbin/pfctl", ["-n", "-a", "com.apple/jisei.dryrun", "-f", file.path], timeout: 30)
                    XCTAssertEqual(r.exitCode, 0, "mode=\(mode) local=\(local) common=\(common) enc=\(enc): \(r.stderr)")
                  }
                }
            }
        }
    }
}
