import XCTest
@testable import JiseiEngine

final class BlockEntryTests: XCTestCase {
    func testAccept() throws {
        let cases: [(String, BlockEntry.Target, Int?, Int?)] = [
            ("example.invalid", .host("example.invalid"), nil, nil),
            ("  Example.INVALID ", .host("example.invalid"), nil, nil),
            ("example.invalid:8080", .host("example.invalid"), nil, 8080),
            ("*.example.invalid", .wildcard("example.invalid"), nil, nil),
            ("localhost", .host("localhost"), nil, nil),
            ("192.0.2.1", .ipv4("192.0.2.1"), nil, nil),
            ("192.0.2.0/24", .ipv4("192.0.2.0"), 24, nil),
            ("192.0.2.0/24:443", .ipv4("192.0.2.0"), 24, 443),
            ("192.0.2.1:80", .ipv4("192.0.2.1"), nil, 80),
            ("2001:db8::1", .ipv6("2001:db8::1"), nil, nil),
            ("2001:DB8:0:0::1", .ipv6("2001:db8::1"), nil, nil),
            ("2001:db8::/32", .ipv6("2001:db8::"), 32, nil),
            ("[2001:db8::1]:443", .ipv6("2001:db8::1"), nil, 443),
            ("[2001:db8::]/32:443", .ipv6("2001:db8::"), 32, 443),
            ("*:443", .any, nil, 443),
        ]
        for (s, t, p, port) in cases {
            let e = try BlockEntry.parse(s)
            XCTAssertEqual(e.target, t, s); XCTAssertEqual(e.prefix, p, s); XCTAssertEqual(e.port, port, s)
        }
    }

    func testReject() {
        let long = String(repeating: "a", count: 64) + ".invalid"
        let tooBig = (0..<4).map { _ in String(repeating: "a", count: 63) }.joined(separator: ".") + ".invalid"
        let cases: [(String, BlockEntryError)] = [
            ("", .empty), ("   ", .empty),
            ("23.236.48.0/240", .badPrefix), ("192.0.2.0/33", .badPrefix), ("192.0.2.0/-1", .badPrefix),
            ("2001:db8::/129", .badPrefix), ("2001:db8::/", .badPrefix), ("example.invalid/8", .badPrefix),
            ("example.invalid:0", .badPort), ("example.invalid:65536", .badPort), ("example.invalid:", .badPort),
            ("example.invalid:80:80", .badAddress),
            ("*", .badSyntax), ("*/8", .badSyntax),
            ("-a.invalid", .badHostname), ("a-.invalid", .badHostname), ("a..invalid", .badHostname),
            ("a_b.invalid", .badHostname), (long, .badHostname), (tooBig, .badHostname),
            ("1.2.3", .badHostname), ("999.1.1.1", .badHostname), (".invalid", .badHostname),
            ("*.*.invalid", .badHostname), ("*.", .badHostname),
            ("exämple.invalid", .badSyntax), ("a b.invalid", .badSyntax), ("a\nb.invalid", .badSyntax),
            ("a;b.invalid", .badHostname), ("a\"b.invalid", .badHostname),
            ("[2001:db8::1", .badSyntax), ("[192.0.2.1]:80", .badAddress),
            (String(repeating: "a", count: 301), .tooLong),
        ]
        for (s, err) in cases {
            XCTAssertThrowsError(try BlockEntry.parse(s), s) { XCTAssertEqual($0 as? BlockEntryError, err, s) }
        }
    }

    func testLimits() {
        XCTAssertThrowsError(try BlockEntry.parseAll(Array(repeating: "example.invalid", count: BlockEntry.maxEntries + 1)))
        XCTAssertNoThrow(try BlockEntry.parseAll(Array(repeating: "example.invalid", count: 10)))
    }

    func testFuzzNeverCrashesNorLeaksSyntax() {
        var rng = SystemRandomNumberGenerator()
        let alphabet = Array("abcxyz019.-:/[]*_ ;\"'\n\t#{}$%\\äé") + ["2001:db8::", "192.0.2.", "/24", ":80"].flatMap { Array($0) }
        let planner = BlockPlanner(resolver: FakeResolver(["a.invalid": ["192.0.2.1"]]))
        let ok = try! NSRegularExpression(pattern: "^(# jisei ruleset|table <jisei_(any|p[0-9]+)> persist \\{ [0-9a-f:./]+(, [0-9a-f:./]+)* \\}|(block return|pass) out proto \\{ tcp udp \\} from any to (<jisei_(any|p[0-9]+)>( port [0-9]+)?|any port [0-9]+)|(block return|pass) out proto (tcp|udp) from any to [0-9a-f:./]+( port [0-9]+)?|(block return|pass) out proto (tcp|udp) from any to any( port [0-9]+)?)$")
        for _ in 0..<20_000 {
            let s = String((0..<Int.random(in: 0...40, using: &rng)).map { _ in alphabet.randomElement(using: &rng)! })
            guard let e = try? BlockEntry.parse(s) else { continue }
            for mode in [BlockMode.blocklist, .allowlist] {
                let plan = planner.plan(entries: [e], mode: mode, options: PlanOptions(allowLocalNetworks: true, includeCommonSubdomains: true))
                for l in plan.pfRules.split(separator: "\n") {
                    let line = String(l)
                    XCTAssertNotNil(ok.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)), "\(s) -> \(line)")
                }
                for l in plan.hostsLines { XCTAssertFalse(l.contains("\n") || l.contains(";") || l.contains("\""), s) }
            }
        }
    }
}
