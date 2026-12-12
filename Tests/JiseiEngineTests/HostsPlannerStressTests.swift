import XCTest
@testable import JiseiEngine

final class HostsPlannerStressTests: XCTestCase {
    var dir: URL!
    var url: URL!
    let block = ["0.0.0.0\ta.invalid", "::\ta.invalid", "0.0.0.0\tb.invalid", "::\tb.invalid"]

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("jisei-hstress-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("hosts")
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }
    func bytes() -> Data { (try? Data(contentsOf: url)) ?? Data() }
    func put(_ s: String) throws { try Data(s.utf8).write(to: url) }

    static let linePool = ["127.0.0.1\tlocalhost", "255.255.255.255\tbroadcasthost", "::1             localhost", "# comment", "#", "", "   ", "\t",
                           "192.0.2.7\tmine.invalid", "192.0.2.7\tmine.invalid", "0.0.0.0\ta.invalid", "# BEGIN JISEI extra", "# END JISEI x", " # END JISEI",
                           "#BEGIN JISEI", "192.0.2.8 dup.invalid dup2.invalid # trailing", "::1\tlocalhost\t", "é unicode ok 🙂", "0.0.0.0 a.invalid"]

    func randomHosts(_ g: inout SplitMix64, crlf: Bool, trailingNewline: Bool) -> String {
        let lines = (0..<Int.random(in: 0...30, using: &g)).map { _ in Self.linePool[Int.random(in: 0..<Self.linePool.count, using: &g)] }
        let nl = crlf ? "\r\n" : "\n"
        return lines.joined(separator: nl) + (trailingNewline && !lines.isEmpty ? nl : "")
    }

    // roundtrip: write then remove == original bytes, for any original that ends in a newline (LF or CRLF)
    func testApplyRemoveRoundTripRandom() throws {
        for seed in UInt64(1)...400 {
            var g = SplitMix64(seed: seed)
            let original = randomHosts(&g, crlf: Bool.random(using: &g), trailingNewline: true)
            try put(original)
            let h = HostsController(path: url)
            try h.apply(block)
            XCTAssertTrue(h.verify(block), "seed \(seed)")
            try h.remove()
            XCTAssertEqual(String(decoding: bytes(), as: UTF8.self), original, "seed \(seed)")
        }
    }

    // invariant: lines outside the markers are never altered while the block is applied (any number of times)
    func testForeignLinesUntouchedWhileBlockActive() throws {
        for seed in UInt64(1)...300 {
            var g = SplitMix64(seed: seed)
            let original = randomHosts(&g, crlf: Bool.random(using: &g), trailingNewline: true)
            try put(original)
            let h = HostsController(path: url)
            try h.apply(block); try h.apply(block); try h.apply(["0.0.0.0\tz.invalid"])
            let text = String(decoding: bytes(), as: UTF8.self)
            let suffix = "# BEGIN JISEI\n0.0.0.0\tz.invalid\n# END JISEI\n"
            XCTAssertTrue(text.hasSuffix(suffix), "seed \(seed)")
            XCTAssertEqual(String(text.dropLast(suffix.count)), original, "seed \(seed)")
        }
    }

    // idempotence: apply twice == once; remove twice == once
    func testIdempotence() throws {
        for seed in UInt64(1)...100 {
            var g = SplitMix64(seed: seed)
            try put(randomHosts(&g, crlf: false, trailingNewline: true))
            let h = HostsController(path: url)
            try h.apply(block); let once = bytes()
            try h.apply(block); XCTAssertEqual(bytes(), once, "seed \(seed)")
            try h.remove(); let gone = bytes()
            try h.remove(); XCTAssertEqual(bytes(), gone, "seed \(seed)")
        }
    }

    // A hosts file with no final newline must come back byte-identical after apply + remove.
    func testNoTrailingNewlineSurvivesRoundTrip() throws {
        let original = "127.0.0.1\tlocalhost\n# last line, no newline"
        try put(original)
        let h = HostsController(path: url)
        try h.apply(block); try h.remove()
        XCTAssertEqual(String(decoding: bytes(), as: UTF8.self), original, "remove() appended a newline the user did not have")
    }

    // A hosts file that is not valid UTF-8 (a latin-1 comment) must never be wiped by apply().
    func testNonUTF8HostsFileIsNotDestroyed() throws {
        var raw = Data("127.0.0.1\tlocalhost\n# caf".utf8); raw.append(0xE9); raw.append(Data("\n192.0.2.7\tmine.invalid\n".utf8))
        try raw.write(to: url)
        let h = HostsController(path: url)
        _ = try? h.apply(block)
        let after = bytes()
        XCTAssertTrue(after.range(of: Data("mine.invalid".utf8)) != nil && after.range(of: Data("localhost".utf8)) != nil,
                      "apply() on a non-UTF-8 hosts file replaced every user line with just the Jisei block")
    }

    // A stray BEGIN with no END (hand edit, other tool) must not swallow the user's lines after it.
    func testOrphanBeginDoesNotEatFollowingUserLines() throws {
        try put("127.0.0.1\tlocalhost\n# BEGIN JISEI\n0.0.0.0\told.invalid\n192.0.2.7\tmine.invalid\n")
        let h = HostsController(path: url)
        try h.remove()
        XCTAssertTrue(String(decoding: bytes(), as: UTF8.self).contains("mine.invalid"), "remove() deleted user lines after an unterminated marker")
    }

    // A tool or editor that rewrote the file with CRLF endings while the block was live must not leave the block behind.
    func testBlockRemovableAfterCRLFConversion() throws {
        try put("127.0.0.1\tlocalhost\n")
        let h = HostsController(path: url)
        try h.apply(block)
        try put(String(decoding: bytes(), as: UTF8.self).replacingOccurrences(of: "\n", with: "\r\n"))
        try h.remove()
        XCTAssertFalse(String(decoding: bytes(), as: UTF8.self).contains("a.invalid"), "block lines remain after remove() when markers carry a trailing CR")
    }

    func testBlockLineInjectionRefused() throws {
        try put("127.0.0.1\tlocalhost\n")
        let h = HostsController(path: url)
        for bad in ["0.0.0.0\tx.invalid\n127.0.0.1\tbank.invalid", "# END JISEI", "#x", "\n"] { XCTAssertThrowsError(try h.apply([bad]), bad.debugDescription) }
        XCTAssertEqual(String(decoding: bytes(), as: UTF8.self), "127.0.0.1\tlocalhost\n", "a refused apply must not touch the file")
    }

    func testMissingAndEmptyFile() throws {
        let h = HostsController(path: url)
        try h.remove()   // missing file: no throw
        try h.apply(block)
        try h.remove()
        XCTAssertEqual(bytes(), Data())
        try put("")
        try h.apply([]); XCTAssertTrue(h.verify([]))
        try h.remove(); XCTAssertEqual(bytes(), Data())
    }

    func testPermissionsPreserved() throws {
        try put("127.0.0.1\tlocalhost\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let h = HostsController(path: url)
        try h.apply(block); try h.remove()
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int, 0o600)
    }

    func testHugeFile() throws {
        let line = "192.0.2.9\thost%d.invalid  # filler\n"
        var s = ""; for i in 0..<200_000 { s += String(format: line, i) }
        try put(s)
        let h = HostsController(path: url)
        let t = Date()
        try h.apply(block); XCTAssertTrue(h.verify(block)); try h.remove()
        XCTAssertEqual(String(decoding: bytes(), as: UTF8.self), s)
        XCTAssertLessThan(Date().timeIntervalSince(t), 10)
    }

    func testVerifyRejectsDuplicatedOrReorderedMarkers() throws {
        let h = HostsController(path: url)
        try put("# END JISEI\n# BEGIN JISEI\n" + block.joined(separator: "\n") + "\n")
        XCTAssertFalse(h.verify(block), "END before BEGIN")
        try put("# BEGIN JISEI\n" + block.joined(separator: "\n") + "\n# END JISEI\n# BEGIN JISEI\n# END JISEI\n")
        XCTAssertFalse(h.verify(block), "second marker pair")
    }

    // MARK: planner

    func pfctlParses(_ rules: String, _ note: String) throws {
        guard FileManager.default.isExecutableFile(atPath: "/sbin/pfctl") else { throw XCTSkip("no pfctl") }
        let f = dir.appendingPathComponent("r-\(UUID().uuidString).conf")
        try rules.write(to: f, atomically: true, encoding: .utf8)
        let r = try SystemProcessRunner().run("/sbin/pfctl", ["-n", "-a", "com.apple/jisei.dryrun", "-f", f.path], timeout: 30)
        XCTAssertEqual(r.exitCode, 0, "\(note): \(r.stderr)")
    }

    static let entryPool = ["a.invalid", "b.example.com", "*.wild.invalid", "www.news.invalid", "192.0.2.0/24", "192.0.2.1", "10.1.2.3/8", "1.2.3.4/0", "1.2.3.4/32",
                            "2001:db8::/32", "2001:db8::1", "::/0", "::1/128", "[2001:db8::5]:443", "192.0.2.5:65535", "*:8080", "*:1", "x.invalid:443", "google.com", "mail.google.com",
                            "youtube.com:443", "facebook.com", "twitter.com", "netflix.com", "[::1]/64:53", "xn--bcher-kva.example", "localhost", "a.b.c.d.e.f.g.h.invalid"]

    func randomPlan(_ g: inout SplitMix64) throws -> (entries: [BlockEntry], mode: BlockMode, opts: PlanOptions, plan: BlockPlan) {
        let n = Int.random(in: 1...8, using: &g)
        let entries = try BlockEntry.parseAll((0..<n).map { _ in Self.entryPool[Int.random(in: 0..<Self.entryPool.count, using: &g)] })
        let resolver = FakeResolver(["a.invalid": ["192.0.2.10", "2001:db8::10"], "x.invalid": ["192.0.2.11"], "b.example.com": ["192.0.2.12"], "www.news.invalid": ["192.0.2.13"],
                                     "news.invalid": ["192.0.2.14"], "wild.invalid": ["192.0.2.15"], "twitter.com": ["192.0.2.16"], "localhost": ["127.0.0.1", "::1"]])
        let mode: BlockMode = Bool.random(using: &g) ? .blocklist : .allowlist
        let o = PlanOptions(allowLocalNetworks: .random(using: &g), includeCommonSubdomains: .random(using: &g), blockEncryptedDNS: .random(using: &g), blockVPNSites: .random(using: &g))
        return (entries, mode, o, BlockPlanner(resolver: resolver).plan(entries: entries, mode: mode, options: o))
    }

    // invariant: every pf line obeys a strict grammar and every random plan passes real pfctl -n
    func testRandomPlansAreStrictGrammarAndPfctlValid() throws {
        let rule = try NSRegularExpression(pattern: #"^(# jisei ruleset|table <jisei_(any|p[0-9]+)> persist \{ [0-9a-f:./]+(, [0-9a-f:./]+)* \}|(block return|pass) out proto \{ tcp udp \} from any to (<jisei_(any|p[0-9]+)>( port [0-9]+)?|any port [0-9]+)|(block return|pass) out proto (tcp|udp) from any to ((any|[0-9a-f:.]+(/[0-9]{1,3})?)( port [0-9]{1,5})?|any port [0-9]{1,5})|block return out proto (tcp|udp) from any to any)$"#)
        let hostLine = try NSRegularExpression(pattern: #"^(0\.0\.0\.0|::)\t[a-z0-9]([a-z0-9.-]*[a-z0-9])?$"#)
        for seed in UInt64(1)...40 {
            var g = SplitMix64(seed: seed)
            let (_, mode, o, plan) = try randomPlan(&g)
            for l in plan.pfRules.split(separator: "\n", omittingEmptySubsequences: false).dropLast() {
                let s = String(l)
                XCTAssertNotNil(rule.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), "seed \(seed): odd pf line \(s.debugDescription)")
            }
            XCTAssertTrue(plan.pfRules.hasSuffix("\n"), "seed \(seed)")
            for l in plan.hostsLines { XCTAssertNotNil(hostLine.firstMatch(in: l, range: NSRange(l.startIndex..., in: l)), "seed \(seed): \(l.debugDescription)") }
            try pfctlParses(plan.pfRules, "seed \(seed) mode \(mode) \(o)")
        }
    }

    // A hostile or buggy resolver must not be able to inject rules or hosts lines.
    func testHostileResolverOutputNeverReachesRules() throws {
        let evil = ["1.2.3.4\nblock all", "any", "::/0", "0.0.0.0/0", "1.2.3.4 port 1", "*", "fe80::1%lo0", "evil.invalid", "", "1.2.3.4; pass all", "{1.2.3.4}"]
        let r = FakeResolver(["a.invalid": evil])
        for mode in [BlockMode.blocklist, .allowlist] {
            let p = BlockPlanner(resolver: r).plan(entries: try BlockEntry.parseAll(["a.invalid"]), mode: mode,
                                                   options: PlanOptions(allowLocalNetworks: false, includeCommonSubdomains: false, blockEncryptedDNS: false))
            for bad in ["pass all", "block all", "0.0.0.0/0", "evil.invalid", "{1", ";", "%", "any port"] {
                XCTAssertFalse(p.pfRules.replacingOccurrences(of: "from any to any port", with: "").contains(bad), "\(mode): \(bad)")
            }
            try pfctlParses(p.pfRules, "hostile \(mode)")
        }
    }

    // idempotence / determinism: duplicates collapse, repeat planning is stable
    func testPlanDeterministicAndDuplicatesCollapse() throws {
        for seed in UInt64(1)...30 {
            var g = SplitMix64(seed: seed)
            let (entries, mode, o, plan) = try randomPlan(&g)
            let r = FakeResolver(["a.invalid": ["192.0.2.10", "2001:db8::10"], "x.invalid": ["192.0.2.11"], "b.example.com": ["192.0.2.12"], "www.news.invalid": ["192.0.2.13"],
                                  "news.invalid": ["192.0.2.14"], "wild.invalid": ["192.0.2.15"], "twitter.com": ["192.0.2.16"], "localhost": ["127.0.0.1", "::1"]])
            let again = BlockPlanner(resolver: r).plan(entries: entries + entries, mode: mode, options: o)
            XCTAssertEqual(again, plan, "seed \(seed): duplicated entries changed the plan")
        }
    }

    // A host ending in "facebook.com"/"twitter.com"/"netflix.com" without a dot boundary is not that service.
    func testSuffixMatchRespectsLabelBoundary() throws {
        let p = BlockPlanner(resolver: FakeResolver()).plan(entries: try BlockEntry.parseAll(["notfacebook.com", "mytwitter.com", "notnetflix.com"]), mode: .blocklist,
                                                           options: PlanOptions(allowLocalNetworks: false, includeCommonSubdomains: true, blockEncryptedDNS: false))
        XCTAssertFalse(p.pfRules.contains("157.240.0.0/16"), "blocking notfacebook.com blocks all of Facebook's ranges")
        XCTAssertFalse(p.hostsLines.contains("0.0.0.0\tapi.twitter.com"), "blocking mytwitter.com also blocks api.twitter.com")
        XCTAssertFalse(p.hostsLines.contains("0.0.0.0\tnflxext.com"), "blocking notnetflix.com also blocks nflxext.com")
    }

    // Allowlisting "google.com:443" must not open every Google range on every port.
    func testAllowlistPortRestrictionKeptForGoogle() throws {
        let p = BlockPlanner(resolver: FakeResolver()).plan(entries: try BlockEntry.parseAll(["google.com:443"]), mode: .allowlist,
                                                           options: PlanOptions(allowLocalNetworks: false, includeCommonSubdomains: false))
        let tables = BlockPlan.tables(in: p.pfRules)
        XCTAssertEqual(tables.map(\.name), ["jisei_p443"], "port 443 restriction was dropped")
        XCTAssertTrue(tables[0].members.contains("8.8.8.0/24"))
        XCTAssertTrue(p.pfRules.contains("pass out proto { tcp udp } from any to <jisei_p443> port 443\n"))
    }

    func testHeavyUser10kEntries() throws {
        var table: [String: [String]] = [:]
        let names = (0..<BlockEntry.maxEntries).map { "site\($0).invalid" }
        for (i, n) in names.enumerated() { table[n] = ["192.0.2.\(i % 250 + 1)", "2001:db8::\(String(i, radix: 16))"] }
        let t = Date()
        let p = BlockPlanner(resolver: FakeResolver(table)).plan(entries: try BlockEntry.parseAll(names), mode: .blocklist,
                                                                  options: PlanOptions(allowLocalNetworks: false, includeCommonSubdomains: true))
        XCTAssertLessThan(Date().timeIntervalSince(t), 20, "planning 10k entries with common subdomains")
        XCTAssertGreaterThan(p.hostsLines.count, 2 * names.count)
        // the hosts file must still round-trip at this size
        try Data("127.0.0.1\tlocalhost\n".utf8).write(to: url)
        let h = HostsController(path: url)
        try h.apply(p.hostsLines); XCTAssertTrue(h.verify(p.hostsLines)); try h.remove()
        XCTAssertEqual(String(decoding: bytes(), as: UTF8.self), "127.0.0.1\tlocalhost\n")
    }

    // Every built-in bypass table item must itself pass the entry parser, or the rules it feeds are untrusted text.
    func testBypassTablesAreValidEntries() {
        for h in BypassTables.encryptedDNSHostnames + BypassTables.vpnSiteHostnames { XCTAssertTrue(BlockEntry.isValidHostname(h), h) }
        for a in BypassTables.encryptedDNSAddresses { XCTAssertNotNil(try? BlockEntry.parse(a), a) }
    }

    func testPfctlAcceptsExtremePrefixesAndPorts() throws {
        let es = try BlockEntry.parseAll(["1.2.3.4/0", "::/0", "0.0.0.0/32", "255.255.255.255:65535", "[ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff]:1", "*:65535", "::ffff:1.2.3.4"])
        for mode in [BlockMode.blocklist, .allowlist] {
            let p = BlockPlanner(resolver: FakeResolver()).plan(entries: es, mode: mode, options: PlanOptions(allowLocalNetworks: true, includeCommonSubdomains: false))
            try pfctlParses(p.pfRules, "extreme \(mode)")
        }
    }
}
