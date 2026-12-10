import XCTest
@testable import JiseiEngine

final class BlockPlannerTests: XCTestCase {
    let resolver = FakeResolver(["example.invalid": ["192.0.2.10", "2001:db8::10"], "m.example.invalid": ["192.0.2.11"]])

    func pair(_ verb: String, _ target: String) -> [String] {
        ["tcp", "udp"].map { "\(verb) out proto \($0) from any to \(target)" }
    }
    func plan(_ inputs: [String], _ mode: BlockMode, local: Bool = false, common: Bool = false) throws -> BlockPlan {
        BlockPlanner(resolver: resolver).plan(entries: try BlockEntry.parseAll(inputs), mode: mode,
                                              options: PlanOptions(allowLocalNetworks: local, includeCommonSubdomains: common, blockEncryptedDNS: false))
    }

    func testBlocklistSnapshot() throws {
        let p = try plan(["example.invalid", "192.0.2.0/24", "2001:db8::/32", "192.0.2.5:443"], .blocklist, common: true)
        var exp = ["# jisei ruleset"]
        for t in ["192.0.2.10", "2001:db8::10", "192.0.2.11", "192.0.2.0/24", "2001:db8::/32", "192.0.2.5 port 443"] {
            exp += pair("block return", t)
        }
        XCTAssertEqual(p.pfRules, exp.joined(separator: "\n") + "\n")
        XCTAssertEqual(p.hostsLines, ["example.invalid", "m.example.invalid", "www.example.invalid"].flatMap { ["0.0.0.0\t\($0)", "::\t\($0)"] })
    }

    func testBlocklistIgnoresLocalOption() throws {
        XCTAssertEqual(try plan(["example.invalid"], .blocklist, local: true).pfRules, try plan(["example.invalid"], .blocklist, local: false).pfRules)
    }

    func testAllowlistLocalOff() throws {
        let p = try plan(["example.invalid"], .allowlist)
        var exp = ["# jisei ruleset", "block return out proto tcp from any to any", "block return out proto udp from any to any"]
        exp += pair("pass", "192.0.2.10") + pair("pass", "2001:db8::10")
        for port in [53, 123, 67, 68, 5353] { exp += ["udp", "tcp"].map { "pass out proto \($0) from any to any port \(port)" } }
        XCTAssertEqual(p.pfRules, exp.joined(separator: "\n") + "\n")
        XCTAssertEqual(p.hostsLines, [])
    }

    func testAllowlistLocalOnPassesPrivateRanges() throws {
        let on = try plan(["example.invalid"], .allowlist, local: true).pfRules
        for n in ["127.0.0.0/8", "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16", "::1", "fe80::/10"] {
            XCTAssertTrue(on.contains("pass out proto tcp from any to \(n)\n"), n)
        }
        let off = try plan(["example.invalid"], .allowlist, local: false).pfRules
        XCTAssertFalse(off.contains("10.0.0.0/8"))
        // #86: the two options are independent
        let common = try plan(["example.invalid"], .allowlist, local: false, common: true).pfRules
        XCTAssertFalse(common.contains("10.0.0.0/8"))
        XCTAssertTrue(common.contains("192.0.2.11"))
    }

    func testWildcardExpandsAndPortSkipsHosts() throws {
        let p = try plan(["*.example.invalid"], .blocklist)
        XCTAssertTrue(p.hostsLines.contains("0.0.0.0\texample.invalid"))
        XCTAssertTrue(p.hostsLines.contains("0.0.0.0\twww.example.invalid"))
        XCTAssertTrue(p.hostsLines.contains("0.0.0.0\tm.example.invalid"))
        XCTAssertEqual(try plan(["example.invalid:443"], .blocklist).hostsLines, [])
    }

    func testAnyWithPort() throws {
        XCTAssertTrue(try plan(["*:443"], .blocklist).pfRules.contains("to any port 443\n"))
    }

    func testRulesAreDeduped() throws {
        let one = try plan(["192.0.2.1"], .blocklist).pfRules
        XCTAssertEqual(try plan(["192.0.2.1", "192.0.2.1"], .blocklist).pfRules, one)
    }

    func testGoogle() throws {
        XCTAssertTrue(BlockPlanner.isGoogle("mail.google.com"))
        XCTAssertTrue(BlockPlanner.isGoogle("youtube.com"))
        XCTAssertFalse(BlockPlanner.isGoogle("example.invalid"))
        let allow = try plan(["google.com"], .allowlist).pfRules
        XCTAssertTrue(allow.contains("from any to 74.125.0.0/16\n"))
        XCTAssertTrue(allow.contains("from any to 2a00:1450::/32\n"))
        XCTAssertTrue(allow.contains("from any to 23.236.48.0/20\n"))
        XCTAssertFalse(allow.contains("/240"))
        // blocklist: Google is blocked by hosts only (legacy), not by IP range
        let block = try plan(["google.com"], .blocklist)
        XCTAssertEqual(block.pfRules, "# jisei ruleset\n")
        XCTAssertTrue(block.hostsLines.contains("0.0.0.0\tgoogle.com"))
    }

    func testBuiltInCIDRListsAreValidAndUnique() throws {
        for list in [BlockPlanner.googleCIDRs, BlockPlanner.facebookCIDRs] {
            XCTAssertEqual(Set(list).count, list.count)
            for c in list { XCTAssertNoThrow(try BlockEntry.parse(c), c) }
        }
    }

    func testFreshResolverChangesPlan() throws {
        let entries = try BlockEntry.parseAll(["example.invalid"])
        let o = PlanOptions(allowLocalNetworks: false, includeCommonSubdomains: false)
        let a = BlockPlanner(resolver: FakeResolver(["example.invalid": ["192.0.2.1"]])).plan(entries: entries, mode: .blocklist, options: o)
        let b = BlockPlanner(resolver: FakeResolver(["example.invalid": ["192.0.2.2"]])).plan(entries: entries, mode: .blocklist, options: o)
        XCTAssertNotEqual(a.pfRules, b.pfRules)
        XCTAssertEqual(a.hostsLines, b.hostsLines)
    }

    func testBadResolverOutputIsDropped() throws {
        let r = FakeResolver(["example.invalid": ["192.0.2.1; pass all", "192.0.2.3"]])
        let p = BlockPlanner(resolver: r).plan(entries: try BlockEntry.parseAll(["example.invalid"]), mode: .blocklist,
                                               options: PlanOptions(allowLocalNetworks: false, includeCommonSubdomains: false))
        XCTAssertFalse(p.pfRules.contains("pass"))
        XCTAssertTrue(p.pfRules.contains("192.0.2.3"))
    }
}

final class BypassCoverageTests: XCTestCase {
    let resolver = FakeResolver(["example.invalid": ["192.0.2.10"]])
    func plan(_ mode: BlockMode, enc: Bool = true, vpn: Bool = false) throws -> BlockPlan {
        BlockPlanner(resolver: resolver).plan(entries: try BlockEntry.parseAll(["example.invalid"]), mode: mode,
            options: PlanOptions(allowLocalNetworks: false, includeCommonSubdomains: false, blockEncryptedDNS: enc, blockVPNSites: vpn))
    }
    func hostsHas(_ p: BlockPlan, _ h: String) -> Bool { p.hostsLines.contains("0.0.0.0\t\(h)") && p.hostsLines.contains("::\t\(h)") }

    func testBlocklistDefaultBlocksEncryptedDNS() throws {
        let p = try plan(.blocklist)
        for h in ["mask.icloud.com", "mask-h2.icloud.com", "use-application-dns.net", "dns.google", "cloudflare-dns.com"] {
            XCTAssertTrue(hostsHas(p, h), h)
        }
        for ip in ["8.8.8.8", "1.1.1.1", "2606:4700:4700::1111", "9.9.9.9"] {
            for port in [443, 853] { for proto in ["tcp", "udp"] {
                XCTAssertTrue(p.pfRules.contains("block return out proto \(proto) from any to \(ip) port \(port)\n"), "\(ip) \(port)")
            } }
        }
        XCTAssertFalse(p.pfRules.contains("port 53"))
        XCTAssertFalse(p.pfRules.contains("port 80"))
        XCTAssertTrue(hostsHas(p, "example.invalid"))
    }

    func testEveryRuleToResolverIPIsPort443Or853() throws {
        let p = try plan(.blocklist)
        for line in p.pfRules.split(separator: "\n") where line.contains("8.8.8.8") || line.contains("208.67.222.222") {
            XCTAssertTrue(line.hasSuffix("port 443") || line.hasSuffix("port 853"), String(line))
        }
    }

    func testOptionOffRemovesThem() throws {
        let p = try plan(.blocklist, enc: false)
        XCTAssertFalse(p.hostsLines.contains { $0.contains("icloud.com") || $0.contains("dns.google") })
        XCTAssertFalse(p.pfRules.contains("8.8.8.8"))
        XCTAssertEqual(p.pfRules, try plan(.blocklist, enc: false, vpn: false).pfRules)
    }

    func testAllowlistUnaffected() throws {
        XCTAssertEqual(try plan(.allowlist, enc: true, vpn: true), try plan(.allowlist, enc: false, vpn: false))
    }

    func testVPNSitesOptIn() throws {
        XCTAssertFalse(hostsHas(try plan(.blocklist), "nordvpn.com"))
        let p = try plan(.blocklist, vpn: true)
        XCTAssertTrue(hostsHas(p, "nordvpn.com")); XCTAssertTrue(hostsHas(p, "mullvad.net"))
        XCTAssertEqual(p.pfRules, try plan(.blocklist).pfRules)   // hosts only
    }
}
