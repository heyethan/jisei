import XCTest
@testable import JiseiClient
import JiseiShared

final class ClientTests: XCTestCase {
    var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    func at(_ h: Int, _ m: Int, _ s: Int = 0) -> Date { utc.date(from: DateComponents(timeZone: utc.timeZone, year: 2027, month: 1, day: 15, hour: h, minute: m, second: s))! }

    func testBulkReportCountsDuplicatesAndRejects() {
        let r = EntryReport(text: "a.invalid\n# note\n\n  A.INVALID \nb.invalid\nbad host!\n192.0.2.1\n192.0.2.1\n*\n")
        XCTAssertEqual(r.accepted, ["a.invalid", "b.invalid", "192.0.2.1"])
        XCTAssertEqual(r.duplicates, 2)
        XCTAssertEqual(r.rejected.map(\.line), [6, 9])
        XCTAssertTrue(r.summary.hasPrefix("3 accepted, 2 duplicates, 2 rejected"))
        XCTAssertTrue(r.summary.contains("line 6: bad host!"))
        XCTAssertTrue(EntryReport(text: "bad host!\n").accepted.isEmpty)
    }

    func testProfileRoundTripAndBadNames() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("jisei-prof-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ProfileStore(dir: dir)
        let p = Profile(entries: ["a.invalid", "192.0.2.1"], mode: .allowlist, options: Options(allowLocalNetworks: true, emergencyDelaySeconds: 600, strictness: .gentle))
        try store.save("Deep work_1", p)
        XCTAssertEqual(try store.load("Deep work_1"), p)
        try store.save("b", p)
        XCTAssertEqual(store.list(), ["Deep work_1", "b"])
        try store.delete("b")
        XCTAssertEqual(store.list(), ["Deep work_1"])
        XCTAssertThrowsError(try store.delete("b"))
        XCTAssertThrowsError(try store.load("nope"))
        for bad in ["", "../x", "a/b", "a.b", String(repeating: "a", count: 65), "caf\u{e9}", "a\nb"] {
            XCTAssertFalse(isValidName(bad), bad)
            XCTAssertThrowsError(try store.save(bad, p))
        }
        XCTAssertTrue(isValidName(String(repeating: "a", count: 64)))
    }

    func testClockParsing() {
        XCTAssertTrue(parseClock("5pm")! == (17, 0)); XCTAssertTrue(parseClock("5:30pm")! == (17, 30)); XCTAssertTrue(parseClock("17:00")! == (17, 0))
        XCTAssertTrue(parseClock("12am")! == (0, 0)); XCTAssertTrue(parseClock("12:15 PM")! == (12, 15)); XCTAssertTrue(parseClock("9:05")! == (9, 5))
        for bad in ["5", "13pm", "0pm", "24:00", "5:60", "", "pm", "5:3pm", "noon", "-5pm"] { XCTAssertNil(parseClock(bad), bad) }
    }

    func testUntilNextOccurrenceRolloverAndRange() throws {
        let now = at(15, 0)
        XCTAssertEqual(try secondsUntil("5pm", now: now, calendar: utc), 2 * 3600)
        XCTAssertEqual(try secondsUntil("17:30", now: now, calendar: utc), 2 * 3600 + 1800)
        XCTAssertEqual(try secondsUntil("9am", now: now, calendar: utc), 18 * 3600, "already past today: tomorrow")
        XCTAssertEqual(try secondsUntil("3pm", now: now, calendar: utc), 24 * 3600, "same minute: tomorrow")
        XCTAssertThrowsError(try secondsUntil("3:00pm", now: at(14, 59, 30), calendar: utc), "30 s away is under the minimum")
        XCTAssertEqual(try secondsUntil("3pm", now: at(14, 59), calendar: utc), 60)
        XCTAssertThrowsError(try secondsUntil("later", now: now, calendar: utc))
    }

    func testTwelveHourFormatting() {
        XCTAssertEqual(fmt12(hour: 0, minute: 0), "12:00 am")
        XCTAssertEqual(fmt12(hour: 9, minute: 5), "9:05 am")
        XCTAssertEqual(fmt12(hour: 12, minute: 30), "12:30 pm")
        XCTAssertEqual(fmt12(hour: 17, minute: 30), "5:30 pm")
        XCTAssertEqual(fmt12(hour: 23, minute: 59), "11:59 pm")
        XCTAssertEqual(fmt12(hhmm: "17:30"), "5:30 pm")
        XCTAssertEqual(fmtEnd(at(17, 30).timeIntervalSince1970, calendar: utc), "5:30 pm (Fri)")
    }

    func testFlagsAndDays() throws {
        let f = try Flags(["--until", "5pm", "--strictness", "gentle", "--allow-local", "--yes", "list.txt"])
        XCTAssertEqual(f.positionals, ["list.txt"]); XCTAssertEqual(f.until, "5pm"); XCTAssertTrue(f.yes)
        let p = f.apply(to: Profile(entries: ["a.invalid"], mode: .blocklist, options: Options()))
        XCTAssertEqual(p.options.strictness, .gentle); XCTAssertTrue(p.options.allowLocalNetworks); XCTAssertEqual(p.mode, .blocklist)
        XCTAssertThrowsError(try Flags(["--nope"])); XCTAssertThrowsError(try Flags(["--duration"])); XCTAssertThrowsError(try Flags(["--strictness", "x"]))
        XCTAssertEqual(try parseDays("Mon,fri,sun"), [1, 2, 6])
        XCTAssertThrowsError(try parseDays("mon,xyz"))
    }
}
