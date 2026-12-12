import XCTest
@testable import JiseiEngine

struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

final class BlockEntryEdgeTests: XCTestCase {
    func ok(_ s: String) -> BlockEntry? { try? BlockEntry.parse(s) }

    func testAcceptedAndRejectedShapes() {
        XCTAssertEqual(ok("EXAMPLE.COM")?.target, .host("example.com"))
        XCTAssertEqual(ok("\t example.com \t")?.target, .host("example.com"))
        XCTAssertEqual(ok("xn--bcher-kva.example")?.target, .host("xn--bcher-kva.example"), "punycode accepted")
        XCTAssertNil(ok("bücher.example"), "raw IDN refused (must be punycode)")
        XCTAssertNil(ok("例え.jp"))
        XCTAssertNil(ok(""), "empty"); XCTAssertNil(ok("   "))
        XCTAssertNil(ok("example..com")); XCTAssertNil(ok(".example.com")); XCTAssertNil(ok("-a.example")); XCTAssertNil(ok("a-.example"))
        XCTAssertNil(ok("a_b.example"), "underscore")
        for port in ["0", "65536", "99999", "-1", "+80", "080808", "8 0", "٨٠", ""] { XCTAssertNil(ok("example.com:\(port)"), "port \(port.debugDescription)") }
        XCTAssertEqual(ok("example.com:65535")?.port, 65535); XCTAssertEqual(ok("example.com:1")?.port, 1)
        XCTAssertEqual(ok("example.com:00080")?.port, 80, "leading zeros within 5 digits")
        XCTAssertNil(ok("*")); XCTAssertNil(ok("*:0")); XCTAssertNil(ok("*/8:80")); XCTAssertNil(ok("*.*.example.com")); XCTAssertNil(ok("**.example.com"))
        XCTAssertEqual(ok("*.example.com")?.target, .wildcard("example.com"))
        XCTAssertNil(ok("a*.example.com")); XCTAssertNil(ok("*example.com"))
        XCTAssertNil(ok("example.com/24"), "prefix only on addresses")
        XCTAssertNil(ok("1.2.3.4/33")); XCTAssertNil(ok("1.2.3.4/-1")); XCTAssertNil(ok("1.2.3.4/")); XCTAssertNil(ok("1.2.3.4/024x"))
        XCTAssertNil(ok("::1/129")); XCTAssertNil(ok("::1/12/3"))
        XCTAssertNil(ok("1.2.3")); XCTAssertNil(ok("1.2.3.256")); XCTAssertNil(ok("1.2.3.4.5"))
        XCTAssertNil(ok("0x7f.0.0.1")); XCTAssertNil(ok("2130706433"), "decimal integer IPv4")
        XCTAssertNil(ok("fe80::1%lo0"), "zone ids")
        XCTAssertEqual(ok("[::1]:443")?.port, 443); XCTAssertNil(ok("[::1")); XCTAssertNil(ok("[1.2.3.4]:80")); XCTAssertNil(ok("[]")); XCTAssertNil(ok("[::1]x"))
        XCTAssertNil(ok("[::1]:0")); XCTAssertNil(ok("[::1]:80:90"))
        XCTAssertEqual(ok("[2001:DB8::5]/64:443")?.prefix, 64)
        XCTAssertEqual(ok("::ffff:1.2.3.4")?.target, .ipv6("::ffff:1.2.3.4"))
        XCTAssertEqual(ok("2001:0db8:0000:0000:0000:0000:0000:0005")?.target, .ipv6("2001:db8::5"), "canonicalised")
        XCTAssertEqual(ok("1.2.3.4/0")?.prefix, 0)   // accepted: documents that a /0 entry blocks everything
    }

    // Trailing dot is how FQDNs are written; refusing it silently loses nothing, but a careless user's list entry is rejected. Documented as a finding.
    func testTrailingDotFQDNIsAcceptedOrNormalised() {
        XCTAssertEqual(ok("example.com.")?.target, .host("example.com"), "trailing dot should normalise, not reject")
    }

    func testLengthLimits() {
        let label = String(repeating: "a", count: 63)
        XCTAssertNotNil(ok("\(label).\(label).\(label).\(String(repeating: "b", count: 61))"), "253 bytes")
        XCTAssertNil(ok("\(label).\(label).\(label).\(String(repeating: "b", count: 62))"), "254 bytes")
        XCTAssertNil(ok(String(repeating: "a", count: 64) + ".com"))
        XCTAssertThrowsError(try BlockEntry.parse(String(repeating: "a", count: 301))) { XCTAssertEqual($0 as? BlockEntryError, .tooLong) }
        // 301 bytes of whitespace padding on a valid host: length is checked before trimming
        XCTAssertThrowsError(try BlockEntry.parse("example.com" + String(repeating: " ", count: 300)))
        XCTAssertThrowsError(try BlockEntry.parseAll(Array(repeating: "example.com", count: BlockEntry.maxEntries + 1)))
        XCTAssertEqual(try BlockEntry.parseAll(Array(repeating: "example.com", count: BlockEntry.maxEntries)).count, BlockEntry.maxEntries)
    }

    func testInjectionAttemptsNeverParse() {
        let bad = ["a.example\nblock all", "a.example\r\nblock all", "a.example\0", "a.example; pass all", "a.example # x", "a.example{1}",
                   "{a.example}", "\"a.example\"", "a.example\" port 1", "a.example port 80", "!a.example", "<a.example>", "a.example,b.example",
                   "a.example\\", "$(id).example", "`id`.example", "a.example\u{2028}pass", "a.example\u{85}pass", "a.example\u{FF0E}com",
                   "1.2.3.4 port 1", "1.2.3.4/32 -> any", "::1 ; block", "a.example:80 80", "a.example:80\n", "\u{FEFF}a.example"]
        for s in bad { XCTAssertNil(ok(s), "must reject \(s.debugDescription)") }
    }

    // property: whatever is accepted, the canonical output contains only pf-safe characters
    func testRandomInputsAcceptedOnlyIfPfSafe() {
        let alphabet = Array("abcxyz0129.-:/[]*_ \t\n#{};\"\\%é🙂@!,")
        for seed in UInt64(1)...4000 {
            var g = SplitMix64(seed: seed)
            let s = String((0..<Int.random(in: 0...40, using: &g)).map { _ in alphabet[Int.random(in: 0..<alphabet.count, using: &g)] })
            guard let e = try? BlockEntry.parse(s) else { continue }
            let rendered: String
            switch e.target {
            case .any: rendered = "any"
            case .host(let h), .wildcard(let h), .ipv4(let h), .ipv6(let h): rendered = h
            }
            XCTAssertTrue(rendered.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || ".-:".contains($0)) }, "seed \(seed): \(s.debugDescription) -> \(rendered)")
            if let p = e.port { XCTAssertTrue((1...65535).contains(p), "seed \(seed)") }
            if let p = e.prefix { XCTAssertTrue((0...128).contains(p), "seed \(seed)") }
            // idempotent: parsing the canonical form gives the same entry
            if case .host(let h) = e.target { XCTAssertEqual(ok(h)?.target, e.target, "seed \(seed)") }
        }
    }

    func testRandomIPv4RoundTrip() {
        for seed in UInt64(1)...1000 {
            var g = SplitMix64(seed: seed)
            let o = (0..<4).map { _ in Int.random(in: 0...255, using: &g) }
            let s = o.map(String.init).joined(separator: ".")
            XCTAssertEqual(ok(s)?.target, .ipv4(s), "seed \(seed)")
        }
    }
}
