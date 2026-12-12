import XCTest
@testable import JiseiShared

/// Small seeded PRNG so every randomized failure reproduces from its printed seed.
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

final class ProtocolStressTests: XCTestCase {
    func pair() -> (Int32, Int32) {
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        Frame.setTimeouts(fds[0], seconds: 1); Frame.setTimeouts(fds[1], seconds: 1)
        return (fds[0], fds[1])
    }

    func randomString(_ g: inout SplitMix64, max: Int) -> String {
        let alphabet = Array("abcXYZ019 -_.:/[]*\"{};#\n\t\\é漢🙂")
        return String((0..<Int.random(in: 0...max, using: &g)).map { _ in alphabet[Int.random(in: 0..<alphabet.count, using: &g)] })
    }

    func randomOptions(_ g: inout SplitMix64) -> Options {
        Options(allowLocalNetworks: .random(using: &g), includeCommonSubdomains: .random(using: &g),
                emergencyDelaySeconds: Bool.random(using: &g) ? Int.random(in: Int.min...Int.max, using: &g) : nil,
                blockEncryptedDNS: .random(using: &g), blockVPNSites: .random(using: &g), strictness: Bool.random(using: &g) ? .locked : .gentle)
    }

    func randomRequest(_ g: inout SplitMix64) -> Request {
        let ents = (0..<Int.random(in: 0...5, using: &g)).map { _ in randomString(&g, max: 40) }
        let mode: Mode = Bool.random(using: &g) ? .blocklist : .allowlist
        switch Int.random(in: 0..<10, using: &g) {
        case 0: return .status
        case 1: return .startBlock(entries: ents, mode: mode, options: randomOptions(&g), durationSeconds: Int.random(in: Int.min...Int.max, using: &g))
        case 2: return .previewBlock(entries: ents, mode: mode, options: randomOptions(&g), durationSeconds: Int.random(in: Int.min...Int.max, using: &g))
        case 3: return .extendBlock(seconds: Int.random(in: Int.min...Int.max, using: &g))
        case 4: return .addSchedule(Schedule(name: randomString(&g, max: 10), weekdays: (0..<3).map { _ in Int.random(in: -3...9, using: &g) },
                                             start: randomString(&g, max: 6), durationSeconds: Int.random(in: Int.min...Int.max, using: &g),
                                             entries: ents, mode: mode, options: randomOptions(&g)))
        case 5: return .listSchedules
        case 6: return .removeSchedule(name: randomString(&g, max: 20))
        case 7: return .addEntries(ents)
        case 8: return .requestEmergencyExit
        default: return .confirmEmergencyExit(phrase: randomString(&g, max: 60))
        }
    }

    // roundtrip: any Request survives JSON, including nasty strings and extreme ints
    func testRandomRequestRoundTrip() throws {
        for seed in UInt64(1)...300 {
            var g = SplitMix64(seed: seed)
            let r = randomRequest(&g)
            let back: Request
            do { back = try JSONDecoder().decode(Request.self, from: JSONEncoder().encode(r)) }
            catch { XCTFail("seed \(seed): \(r) failed to roundtrip: \(error)"); continue }
            XCTAssertEqual(back, r, "seed \(seed)")
        }
    }

    func testRandomResponseRoundTrip() throws {
        for seed in UInt64(1)...200 {
            var g = SplitMix64(seed: seed)
            var r = Response(ok: .random(using: &g), error: Bool.random(using: &g) ? randomString(&g, max: 30) : nil, state: randomString(&g, max: 8),
                             remainingSeconds: Bool.random(using: &g) ? Double.random(in: -1e9...1e9, using: &g) : nil,
                             mode: Bool.random(using: &g) ? .allowlist : nil, entryCount: Bool.random(using: &g) ? Int.random(in: 0...10_000, using: &g) : nil,
                             emergencyReadyInSeconds: Bool.random(using: &g) ? 0 : nil, warnings: [randomString(&g, max: 20)],
                             endsAt: Bool.random(using: &g) ? 1.8e9 + Double.random(in: 0...1, using: &g) : nil, strictness: .gentle,
                             pfRuleCount: 3, hostsLineCount: 4, schedules: [], entries: Bool.random(using: &g) ? [randomString(&g, max: 20)] : nil)
            r.schedules = []
            let back = try JSONDecoder().decode(Response.self, from: JSONEncoder().encode(r))
            XCTAssertEqual(back, r, "seed \(seed)")
        }
    }

    // framing roundtrip across sizes incl. 0 and exactly maxSize
    func testFrameRoundTripSizes() throws {
        for n in [0, 1, 3, 4, 5, 255, 256, 65_535, 65_536, 300_000, Frame.maxSize] {
            let (a, b) = pair(); defer { close(a); close(b) }
            var g = SplitMix64(seed: UInt64(n) &+ 7)
            let data = Data((0..<n).map { _ in UInt8.random(in: 0...255, using: &g) })
            let t = Thread { try? Frame.write(a, data) }   // large payload exceeds the socket buffer: write must run concurrently
            t.start()
            XCTAssertEqual(try Frame.read(b), data, "size \(n)")
        }
        let (a, b) = pair(); defer { close(a); close(b) }
        XCTAssertThrowsError(try Frame.write(a, Data(count: Frame.maxSize + 1)))
    }

    func testFrameLengthPrefixEdges() {
        // every prefix above maxSize is refused without waiting for a body
        for n: UInt32 in [UInt32(Frame.maxSize) + 1, 0x7fff_ffff, 0x8000_0000, 0xffff_ffff] {
            let (a, b) = pair(); defer { close(a); close(b) }
            try? Frame.writeAll(a, Data([UInt8(n >> 24), UInt8(n >> 16 & 255), UInt8(n >> 8 & 255), UInt8(n & 255)]))
            XCTAssertThrowsError(try Frame.read(b), "prefix \(n)") { XCTAssertEqual($0 as? Frame.Err, .tooLarge) }
        }
        // zero length is an empty body
        let (a, b) = pair(); defer { close(a); close(b) }
        try? Frame.writeAll(a, Data([0, 0, 0, 0]))
        XCTAssertEqual(try Frame.read(b), Data())
    }

    func testTruncatedFramesAtEveryCut() {
        let body = Data("{\"op\":\"status\"}".utf8)
        let full = Data([0, 0, 0, UInt8(body.count)]) + body
        for cut in 0..<full.count {
            let (a, b) = pair(); defer { close(b) }
            try? Frame.writeAll(a, full.prefix(cut)); close(a)
            XCTAssertThrowsError(try Frame.read(b), "cut at \(cut)") { XCTAssertEqual($0 as? Frame.Err, .closed) }
        }
    }

    func testRandomGarbageIsRejectedOrDecodesToValidRequest() {
        for seed in UInt64(1)...500 {
            var g = SplitMix64(seed: seed)
            let d = Data((0..<Int.random(in: 0...120, using: &g)).map { _ in UInt8.random(in: 0...255, using: &g) })
            if let r = try? JSONDecoder().decode(Request.self, from: d) { XCTFail("seed \(seed): random bytes decoded as \(r)") }
        }
    }

    // contract: unknown ops/fields never accepted, even nested or with duplicate/odd JSON
    func testRequestContractEdges() {
        func decode(_ json: String) -> Request? { try? JSONDecoder().decode(Request.self, from: Data(json.utf8)) }
        XCTAssertNil(decode(#"{"op":"extendBlock","seconds":5,"seconds2":1}"#))
        XCTAssertNil(decode(#"{"op":"extendBlock","seconds":1e30}"#), "overflowing Int")
        XCTAssertNil(decode(#"{"op":"extendBlock","seconds":"5"}"#))
        XCTAssertNil(decode(#"{"op":"extendBlock"}"#))
        XCTAssertNil(decode(#"{"op":"EXTENDBLOCK","seconds":5}"#), "op is case sensitive")
        XCTAssertNil(decode(#"{"op":"status "}"#))
        XCTAssertNil(decode(#"[{"op":"status"}]"#))
        XCTAssertNil(decode(#"{"op":["status"]}"#))
        XCTAssertNil(decode(#"{"op":"addSchedule","name":"n","weekdays":[1],"start":"09:00","durationSeconds":60,"entries":[],"mode":"blocklist","options":{"allowLocalNetworks":false,"includeCommonSubdomains":false},"extra":1}"#))
        XCTAssertNil(decode(#"{"op":"startBlock","entries":["a"],"mode":"blocklist","options":{"allowLocalNetworks":false,"includeCommonSubdomains":false,"strictness":"lax"},"durationSeconds":60}"#))
        XCTAssertNil(decode(#"{"op":"startBlock","entries":["a"],"mode":"denylist","options":{"allowLocalNetworks":false,"includeCommonSubdomains":false},"durationSeconds":60}"#))
        // deeply nested junk must not overflow the stack
        XCTAssertNil(decode(String(repeating: "[", count: 5_000)))
        XCTAssertNil(decode(String(repeating: "{\"a\":", count: 5_000)))
    }

    func testIsValidNameEdges() {
        XCTAssertTrue(isValidName("a")); XCTAssertTrue(isValidName(String(repeating: "a", count: 64)))
        XCTAssertFalse(isValidName("")); XCTAssertFalse(isValidName(String(repeating: "a", count: 65)))
        for bad in ["../x", "a/b", "a.b", "a\nb", "a\0b", "é", "a\u{200B}b", "名前", "a\tb", "~", ".."] { XCTAssertFalse(isValidName(bad), bad.debugDescription) }
        // a name made only of spaces is accepted: it is a profile/schedule file " .json" with no visible name
        XCTAssertFalse(isValidName("   "), "whitespace-only name should not be valid")
        XCTAssertFalse(isValidName(" lead"), "leading/trailing space names are indistinguishable in listings")
    }
}
