import XCTest
@testable import JiseiEngine

final class PlanTablesTests: XCTestCase {
    var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("jisei-tables-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    // MARK: L1

    func testTenThousandIPEntriesStayAHandfulOfRulesAndPfctlAcceptsThem() throws {
        let entries = try BlockEntry.parseAll((0..<BlockEntry.maxEntries).map { "10.\($0 / 65536 % 256).\($0 / 256 % 256).\($0 % 256):\($0 % 3 == 0 ? 443 : 853)" })
        for mode in [BlockMode.blocklist, .allowlist] {
            let p = BlockPlanner(resolver: FakeResolver()).plan(entries: entries, mode: mode, options: PlanOptions(allowLocalNetworks: true, includeCommonSubdomains: false, blockEncryptedDNS: false))
            let rules = p.pfRules.split(separator: "\n").filter { !$0.hasPrefix("#") && !$0.hasPrefix("table") }
            XCTAssertLessThan(rules.count, 30, "\(mode): one rule per address would be 20,000")
            XCTAssertEqual(BlockPlan.tables(in: p.pfRules).map(\.members.count).reduce(0, +), BlockEntry.maxEntries)
            guard FileManager.default.isExecutableFile(atPath: "/sbin/pfctl") else { continue }
            let f = dir.appendingPathComponent("big-\(mode).conf")
            try p.pfRules.write(to: f, atomically: true, encoding: .utf8)
            let t = Date()
            let r = try SystemProcessRunner().run("/sbin/pfctl", ["-n", "-a", "com.apple/jisei.dryrun", "-f", f.path], timeout: 15)
            XCTAssertEqual(r.exitCode, 0, "\(mode): \(r.stderr)")
            XCTAssertLessThan(Date().timeIntervalSince(t), 5)
        }
    }

    func testTablesRoundTripAndUnionIsGrowOnly() {
        let a = "# jisei ruleset\ntable <jisei_any> persist { 192.0.2.1, 192.0.2.2 }\nblock return out proto { tcp udp } from any to <jisei_any>\n"
        XCTAssertEqual(BlockPlan.tables(in: a).map(\.name), ["jisei_any"])
        XCTAssertEqual(BlockPlan.tables(in: a)[0].members, ["192.0.2.1", "192.0.2.2"])
        XCTAssertEqual(BlockPlan.union(a, a), a, "identical input is returned unchanged")
        XCTAssertEqual(BlockPlan.union(a, "# jisei ruleset\n"), a, "a failed lookup never shrinks the plan")
        let b = "# jisei ruleset\ntable <jisei_any> persist { 192.0.2.2, 192.0.2.3 }\ntable <jisei_p443> persist { 192.0.2.9 }\nblock return out proto { tcp udp } from any to <jisei_any>\nblock return out proto { tcp udp } from any to <jisei_p443> port 443\n"
        let u = BlockPlan.union(a, b)
        XCTAssertEqual(BlockPlan.tables(in: u).map(\.members), [["192.0.2.1", "192.0.2.2", "192.0.2.3"], ["192.0.2.9"]])
        XCTAssertEqual(u.split(separator: "\n").filter { $0.hasPrefix("block") }.count, 2)
        XCTAssertEqual(BlockPlan.union(u, b), u)
    }

    // MARK: L4

    func fake(rules: String, tables: [String: String], enabled: Bool = true) -> FakeProcessRunner {
        let f = FakeProcessRunner()
        f.result = { _, args in
            if args == ["-s", "info"] { return ProcessResult(stdout: enabled ? "Status: Enabled\n" : "Status: Disabled\n") }
            if args.suffix(2) == ["-s", "rules"] { return ProcessResult(stdout: rules) }
            if args.suffix(2) == ["-T", "show"] { return tables[args[args.count - 3]].map { ProcessResult(stdout: $0) } ?? ProcessResult(stderr: "no such table", exitCode: 1) }
            return ProcessResult()
        }
        return f
    }

    // The planned rules are two lines; real pfctl output below is what the optimizer made of ~1000 per-IP rules, so counts never match.
    func testVerifyIgnoresOptimizerRewritesButCatchesFlushAndTampering() throws {
        let plan = BlockPlanner(resolver: FakeResolver()).plan(entries: try BlockEntry.parseAll(["8.8.8.8:443", "1.1.1.1:443", "10.1.2.3/8:853"]), mode: .blocklist,
                                                               options: PlanOptions(allowLocalNetworks: false, includeCommonSubdomains: false, blockEncryptedDNS: false)).pfRules
        let shown = """
        block return out inet proto tcp from any to <__automatic_68f4aa1c_0> port = 443
        block return out inet proto tcp from any to <jisei_p443> port = 443
        block return out proto udp from any to <jisei_p443> port = 443
        block return out proto tcp from any to <jisei_p853> port = 853
        block return out proto udp from any to <jisei_p853> port = 853
        """
        let t = ["jisei_p443": "   1.1.1.1\n   8.8.8.8\n", "jisei_p853": "   10.0.0.0/8\n"]
        let dir = self.dir!
        func pf(_ f: FakeProcessRunner) -> PFController { PFController(anchor: "a", runner: f, tokenFile: dir.appendingPathComponent("tok")) }
        XCTAssertTrue(try pf(fake(rules: shown, tables: t)).verify(plan))
        XCTAssertFalse(try pf(fake(rules: shown, tables: t, enabled: false)).verify(plan), "pf disabled")
        XCTAssertFalse(try pf(fake(rules: "", tables: [:])).verify(plan), "anchor flushed (-F all)")
        XCTAssertFalse(try pf(fake(rules: "", tables: t)).verify(plan), "rules flushed but tables left behind")
        XCTAssertFalse(try pf(fake(rules: shown.replacingOccurrences(of: "jisei_p853", with: "x"), tables: t)).verify(plan), "rules no longer use the table")
        XCTAssertFalse(try pf(fake(rules: shown, tables: ["jisei_p443": "   1.1.1.1\n", "jisei_p853": "   10.0.0.0/8\n"])).verify(plan), "address removed from table")
        XCTAssertFalse(try pf(fake(rules: shown, tables: ["jisei_p443": "   1.1.1.1\n   8.8.8.8\n"])).verify(plan), "table gone")
    }

    // MARK: L5

    func plist(_ d: [String: Any], at name: String) throws {
        try FileManager.default.createDirectory(at: URL(fileURLWithPath: name).deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: d, format: .xml, options: 0).write(to: URL(fileURLWithPath: name))
    }

    func testSystemDNSReadsManagedProfileAndPerUserCopy() throws {
        try plist(["DNSSettings": ["DNSProtocol": "HTTPS", "ServerAddresses": ["1.1.1.1", "1.0.0.1"], "ServerURL": "https://Cloudflare-DNS.com/dns-query"]],
                  at: dir.path + "/com.apple.dnsSettings.managed.plist")
        try plist(["DNSSettings": ["DNSProtocol": "TLS", "ServerAddresses": ["9.9.9.9", "1.1.1.1", "2620:FE::fe"], "ServerName": "dns.quad9.net"]],
                  at: dir.path + "/ethan/com.apple.dnsSettings.managed.plist")
        let s = SystemDNS.encryptedServers(in: dir.path)
        XCTAssertEqual(s.addresses, ["1.1.1.1", "1.0.0.1", "9.9.9.9", "2620:fe::fe"])
        XCTAssertEqual(s.hostnames, ["cloudflare-dns.com", "dns.quad9.net"])
    }

    func testSystemDNSIgnoresClearTextHostileAndMissing() throws {
        XCTAssertTrue(SystemDNS.encryptedServers(in: dir.path + "/nope").isEmpty)
        try plist(["DNSSettings": ["DNSProtocol": "Cleartext", "ServerAddresses": ["8.8.8.8"]]], at: dir.path + "/com.apple.dnsSettings.managed.plist")
        XCTAssertTrue(SystemDNS.encryptedServers(in: dir.path).isEmpty)
        try plist(["DNSSettings": ["DNSProtocol": "HTTPS", "ServerAddresses": ["1.1.1.1; pass all", "10.0.0.0/8", "1.2.3.4:53", "dns.evil", "*", "9.9.9.9"], "ServerURL": "https://bad host/\n"]],
                  at: dir.path + "/ethan/com.apple.dnsSettings.managed.plist")
        let s = SystemDNS.encryptedServers(in: dir.path)
        XCTAssertEqual(s.addresses, ["9.9.9.9"])
        XCTAssertEqual(s.hostnames, [])
        try Data("not a plist".utf8).write(to: dir.appendingPathComponent("zed.plist"))
        XCTAssertEqual(SystemDNS.parse(Data("not a plist".utf8)), SystemDNS())
    }

    func testExemptServersAreLeftOutOfEncryptedDNSBlock() throws {
        let o = PlanOptions(allowLocalNetworks: false, includeCommonSubdomains: false, exemptAddresses: ["1.1.1.1", "1.0.0.1"], exemptHostnames: ["cloudflare-dns.com"])
        let p = BlockPlanner(resolver: FakeResolver()).plan(entries: try BlockEntry.parseAll(["a.invalid"]), mode: .blocklist, options: o)
        let members = BlockPlan.tables(in: p.pfRules).flatMap(\.members)
        XCTAssertFalse(members.contains("1.1.1.1") || members.contains("1.0.0.1"))
        XCTAssertTrue(members.contains("8.8.8.8") && members.contains("2606:4700:4700::1111"), "other resolvers stay blocked")
        XCTAssertFalse(p.hostsLines.contains("0.0.0.0\tcloudflare-dns.com"))
        XCTAssertTrue(p.hostsLines.contains("0.0.0.0\tdns.google"))
    }
}
