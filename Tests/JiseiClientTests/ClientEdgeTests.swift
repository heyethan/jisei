import XCTest
@testable import JiseiClient
import JiseiEngine
import JiseiShared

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

final class ClientEdgeTests: XCTestCase {
    func cal(_ tz: String) -> Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: tz)!; return c }

    // MARK: clock parsing

    func testParseClockTable() {
        for (s, want) in [("5pm", 17), ("5PM", 17), ("5 pm", 17), ("12am", 0), ("12pm", 12), ("12:00am", 0), ("12:30pm", 12), ("11:59pm", 23), ("1am", 1), ("00:00", 0), ("23:59", 23), ("9:05", 9), ("17:00", 17)] {
            XCTAssertEqual(parseClock(s)?.hour, want, s)
        }
        for bad in ["", "5", "17", "0pm", "13pm", "0am", "24:00", "23:60", "5:5pm", "5:300pm", "5::30", ":30", "5:", "pm", "am5", "5pmm", "-5pm", "+5pm", "5.30pm", "５pm", "٥pm", "5 :30 pm x",
                    "5\tpm", "noon", "99:99", "1:2:3", "12:00 pm am", "5pm\n"] {
            XCTAssertNil(parseClock(bad), bad.debugDescription)
        }
    }

    func testClockFormatRoundTripAllMinutes() {
        for h in 0..<24 { for m in 0..<60 {
            let r = parseClock(fmt12(hour: h, minute: m))
            XCTAssertEqual(r?.hour, h, "\(h):\(m)"); XCTAssertEqual(r?.minute, m, "\(h):\(m)")
            XCTAssertEqual(parseClock(String(format: "%d:%02d", h, m))?.hour, h)
        } }
    }

    func testParseClockFuzzNeverTraps() {
        let alphabet = Array("0123456789:apm AMP-+.٥é\t\n")
        for seed in UInt64(1)...3000 {
            var g = SplitMix64(seed: seed)
            let s = String((0..<Int.random(in: 0...9, using: &g)).map { _ in alphabet[Int.random(in: 0..<alphabet.count, using: &g)] })
            if let c = parseClock(s) { XCTAssertTrue((0..<24).contains(c.hour) && (0..<60).contains(c.minute), "seed \(seed): \(s.debugDescription)") }
        }
    }

    // MARK: --until

    // property: a returned duration lands exactly on the requested wall-clock minute (unless that local day has a DST change), within 1 min...24 h
    func testSecondsUntilLandsOnRequestedLocalTime() throws {
        let zones = ["UTC", "America/New_York", "Europe/London", "Asia/Kolkata", "Australia/Lord_Howe", "Pacific/Apia", "America/St_Johns", "Pacific/Kiritimati"]
        for seed in UInt64(1)...600 {
            var g = SplitMix64(seed: seed)
            let c = cal(zones[Int.random(in: 0..<zones.count, using: &g)])
            let now = Date(timeIntervalSince1970: Double(Int.random(in: 1_700_000_000...1_900_000_000, using: &g)) + Double.random(in: 0..<1, using: &g))
            let h = Int.random(in: 0..<24, using: &g), m = Int.random(in: 0..<60, using: &g)
            guard let s = try? secondsUntil(String(format: "%02d:%02d", h, m), now: now, calendar: c) else { continue }
            XCTAssertTrue((60...86_400).contains(s), "seed \(seed)")
            let end = now.addingTimeInterval(Double(s) + 1)   // +1: tolerate the sub-second truncation, asserted on its own below
            let comps = c.dateComponents([.hour, .minute], from: end)
            let dayStart = c.startOfDay(for: end), dayEnd = c.date(byAdding: .day, value: 1, to: dayStart)!
            let transition = c.timeZone.nextDaylightSavingTimeTransition(after: dayStart.addingTimeInterval(-1)).map { $0 < dayEnd } ?? false
            if !transition { XCTAssertEqual(comps.hour, h, "seed \(seed) \(c.timeZone.identifier)"); XCTAssertEqual(comps.minute, m, "seed \(seed) \(c.timeZone.identifier)") }
        }
    }

    // The block must not end before the requested time: Int() truncates the interval, so it can end up to 1 s early.
    func testSecondsUntilNeverEndsEarly() throws {
        let c = cal("UTC")
        let now = c.date(from: DateComponents(timeZone: c.timeZone, year: 2027, month: 1, day: 15, hour: 8, minute: 0, second: 0))!.addingTimeInterval(0.9)
        let target = c.date(from: DateComponents(timeZone: c.timeZone, year: 2027, month: 1, day: 15, hour: 9, minute: 0))!
        let s = try secondsUntil("09:00", now: now, calendar: c)
        XCTAssertGreaterThanOrEqual(now.addingTimeInterval(Double(s)), target, "block ends \(target.timeIntervalSince(now.addingTimeInterval(Double(s)))) s before 09:00")
    }

    func testSecondsUntilEdges() throws {
        let c = cal("UTC")
        func at(_ h: Int, _ m: Int, _ s: Int = 0, day: Int = 15) -> Date { c.date(from: DateComponents(timeZone: c.timeZone, year: 2027, month: 1, day: day, hour: h, minute: m, second: s))! }
        XCTAssertEqual(try secondsUntil("00:00", now: at(23, 0), calendar: c), 3600, "across midnight")
        XCTAssertEqual(try secondsUntil("12:00am", now: at(0, 0, 1), calendar: c), 86_399, "just past midnight asks for ~24h")
        XCTAssertEqual(try secondsUntil("09:00", now: at(9, 0), calendar: c), 86_400, "same minute means tomorrow, exactly 24 h")
        XCTAssertThrowsError(try secondsUntil("09:00", now: at(8, 59, 30), calendar: c), "30 s away is under the minimum")
        XCTAssertEqual(try secondsUntil("09:00", now: at(8, 59, 0), calendar: c), 60)
        XCTAssertThrowsError(try secondsUntil("9", now: at(8, 0), calendar: c))
        // fall back in New York is a 25 h day: a result over 24 h would be refused by the daemon later, so it must be refused here
        let ny = cal("America/New_York")
        let nowNY = ny.date(from: DateComponents(timeZone: ny.timeZone, year: 2027, month: 11, day: 6, hour: 12, minute: 30))!
        let s = try? secondsUntil("12:00", now: nowNY, calendar: ny)
        XCTAssertTrue(s == nil || s! <= 86_400, "a result over 24 h would be refused by the daemon later")
        // spring forward: nonexistent 02:30 resolves to a real instant after `now`
        let before = ny.date(from: DateComponents(timeZone: ny.timeZone, year: 2027, month: 3, day: 13, hour: 22, minute: 0))!
        let sec = try secondsUntil("02:30", now: before, calendar: ny)
        XCTAssertTrue((3 * 3600...5 * 3600).contains(sec), "\(sec)")
    }

    // MARK: flags

    func testDurationFlagEdges() {
        func dur(_ v: String) -> Int? { (try? Flags(["--duration", v]))?.duration }
        XCTAssertEqual(dur("1"), 60); XCTAssertEqual(dur("1440"), 86_400); XCTAssertEqual(dur("1e2"), 6000)
        for bad in ["0", "-1", "-0", "1441", "1440.01", "nan", "inf", "-inf", "1e400", "", " 5", "5 ", "abc", "5m", "1,5"] { XCTAssertNil(dur(bad), "should reject \(bad.debugDescription)") }
        XCTAssertThrowsError(try Flags(["--duration"])); XCTAssertThrowsError(try Flags(["--duration", "--yes"])); XCTAssertThrowsError(try Flags(["--until"]))
        // duplicates: last wins, no crash; unknown flags and stray dashes
        XCTAssertEqual(try Flags(["--duration", "5", "--duration", "6"]).duration, 360)
        XCTAssertThrowsError(try Flags(["--bogus"])); XCTAssertThrowsError(try Flags(["--"])); XCTAssertEqual(try Flags(["-"]).positionals, ["-"])
        XCTAssertThrowsError(try Flags(["--strictness", "LOCKED"])); XCTAssertThrowsError(try Flags(["--emergency-delay", "0"]))
    }

    // Sub-minute values round to a 0..59 s duration; the daemon refuses with a generic message, so the client should refuse first.
    func testSubMinuteDurationRefusedByClient() {
        for tiny in ["0.0001", "1e-9", "0.5", "0.99"] {
            XCTAssertThrowsError(try Flags(["--duration", tiny]), "\(tiny) minutes is under the 60 s minimum and should be refused by the client")
            XCTAssertThrowsError(try Flags(["--emergency-delay", tiny]), "emergency delay \(tiny) minutes")
        }
    }

    func testDaysParsing() throws {
        XCTAssertEqual(try parseDays("mon,tue"), [2, 3]); XCTAssertEqual(try parseDays("SUN,sat"), [1, 7]); XCTAssertEqual(try parseDays("monday,mon,MONDAY"), [2])
        for bad in ["", ",", ",,", "mo", "m", "funday", "mon tue", "mon, tue", "mon;tue", "1,2", "mon-fri", "mon,xyz"] { XCTAssertThrowsError(try parseDays(bad), bad.debugDescription) }
        XCTAssertEqual(try parseDays("mon,,tue"), [2, 3], "empty segments tolerated")
        for typo in ["sunxyz", "mondy", "tuesXX", "wedding"] { XCTAssertThrowsError(try parseDays(typo), "\(typo) is not a day; only the first 3 letters are checked") }
    }

    // MARK: bulk lists

    func testBulkListJunk() {
        let bom = "\u{FEFF}"
        XCTAssertEqual(EntryReport(text: bom + "a.invalid\nb.invalid\n").accepted, ["a.invalid", "b.invalid"], "a UTF-8 BOM (Notepad) must not cost the first entry")
        XCTAssertEqual(EntryReport(text: "a.invalid\r\nb.invalid\r\n").accepted, ["a.invalid", "b.invalid"])
        XCTAssertEqual(EntryReport(text: "a.invalid\rb.invalid\r").accepted, ["a.invalid", "b.invalid"], "old Mac line endings")
        XCTAssertEqual(EntryReport(text: "a.invalid\u{2028}b.invalid\u{85}c.invalid").accepted.count, 3)
        XCTAssertEqual(EntryReport(text: "").accepted, []); XCTAssertEqual(EntryReport(text: "\n\n  \n\t\n# only comments\n   # indented\n").accepted, [])
        let r = EntryReport(text: "a.invalid\0b.invalid\n\u{1}\u{2}\n\u{7f}\n" + String(repeating: "x", count: 100_000) + "\n")
        XCTAssertEqual(r.accepted, []); XCTAssertEqual(r.rejected.count, 4)
        XCTAssertTrue(r.summary.count < 2_000, "summary stays short even with a 100 kB line")
    }

    func testBulkListFuzzInvariants() {
        let alphabet = Array("ab.:/*[]-_ \t\n\r#0189é\0{};\"")
        for seed in UInt64(1)...500 {
            var g = SplitMix64(seed: seed)
            let text = String((0..<Int.random(in: 0...200, using: &g)).map { _ in alphabet[Int.random(in: 0..<alphabet.count, using: &g)] })
            let r = EntryReport(text: text)
            for a in r.accepted { XCTAssertNotNil(try? BlockEntry.parse(a), "seed \(seed): accepted \(a.debugDescription) does not parse") }
            XCTAssertEqual(Set(r.accepted.compactMap { try? BlockEntry.parse($0) }).count, r.accepted.count, "seed \(seed): duplicates slipped through")
            let live = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") }.count
            XCTAssertEqual(r.accepted.count + r.duplicates + r.rejected.count, live, "seed \(seed): every live line is accounted for exactly once")
        }
    }

    // heavy user: whatever the report accepts must be something the daemon will take and the wire can carry
    func testBulkListOverLimitIsRefusedByClient() throws {
        let many = (0..<(BlockEntry.maxEntries + 5)).map { "site\($0).invalid" }.joined(separator: "\n")
        XCTAssertLessThanOrEqual(EntryReport(text: many).accepted.count, BlockEntry.maxEntries, "daemon refuses a list over \(BlockEntry.maxEntries) outright; the client should say so")
        let label = String(repeating: "q", count: 50)
        let fat = (0..<9_000).map { "n\($0).\(label).\(label).\(label).invalid" }.joined(separator: "\n")
        let r = EntryReport(text: fat)
        let req = Request.startBlock(entries: r.accepted, mode: .blocklist, options: Options(), durationSeconds: 600)
        XCTAssertLessThanOrEqual(try JSONEncoder().encode(req).count, Frame.maxSize, "\(r.accepted.count) valid entries make a request the wire refuses (error is just 'io'/tooLarge)")
    }

    // MARK: profiles

    func testProfileStoreEdges() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("jisei-pedge-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ProfileStore(dir: dir)
        let p = Profile(entries: ["a.invalid"], mode: .blocklist, options: Options())
        for bad in ["", "../escape", "a/b", "..", ".", "a\0b", String(repeating: "a", count: 65), "a.json", "x\ny"] {
            XCTAssertThrowsError(try store.save(bad, p), bad.debugDescription); XCTAssertThrowsError(try store.load(bad)); XCTAssertThrowsError(try store.delete(bad))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.deletingLastPathComponent().appendingPathComponent("escape.json").path))
        // damaged files give a clear error, not a crash or an empty profile
        try store.save("good", p)
        for junk in [Data(), Data("{".utf8), Data("[]".utf8), Data("{\"entries\":[1],\"mode\":\"blocklist\"}".utf8), Data([0xff, 0xfe, 0x00])] {
            try junk.write(to: dir.appendingPathComponent("broken.json"))
            XCTAssertThrowsError(try store.load("broken")) { XCTAssertTrue(($0 as? CLIError)?.message.contains("damaged") == true, "\($0)") }
        }
        // a 10k-entry profile round-trips
        let big = Profile(entries: (0..<10_000).map { "h\($0).invalid" }, mode: .allowlist, options: Options(emergencyDelaySeconds: 61, strictness: .gentle))
        try store.save("big", big); XCTAssertEqual(try store.load("big"), big)
    }

    // On a case-insensitive volume (the macOS default) "Work" and "work" are one file: the second save silently destroys the first.
    func testProfileNamesDifferingOnlyInCaseDoNotClobber() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("jisei-pcase-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ProfileStore(dir: dir)
        let a = Profile(entries: ["a.invalid"], mode: .blocklist, options: Options()), b = Profile(entries: ["b.invalid"], mode: .allowlist, options: Options())
        try store.save("Work", a)
        let second: ()? = try? store.save("work", b)
        let after = try? store.load("Work")
        XCTAssertTrue(second == nil || after == a, "saving 'work' overwrote 'Work' (list now: \(store.list()))")
    }

    func testConcurrentProfileSavesNeverTearAFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("jisei-pconc-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ProfileStore(dir: dir)
        DispatchQueue.concurrentPerform(iterations: 80) { i in
            let p = Profile(entries: (0..<(i % 20 + 1)).map { "h\($0).invalid" }, mode: .blocklist, options: Options())
            try? store.save("shared", p)
            _ = try? store.load("shared")
        }
        XCTAssertNoThrow(try store.load("shared"))
    }
}
