import Foundation

private let dayNames = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
private let fullDayNames = ["sun": "sunday", "mon": "monday", "tue": "tuesday", "wed": "wednesday", "thu": "thursday", "fri": "friday", "sat": "saturday"]

/// "5pm", "5:30pm", "5:30 pm", "17:00". A bare number is ambiguous and refused.
public func parseClock(_ s: String) -> (hour: Int, minute: Int)? {
    var t = s.lowercased().replacingOccurrences(of: " ", with: "")
    var pm: Bool?
    if t.hasSuffix("am") || t.hasSuffix("pm") { pm = t.hasSuffix("pm"); t.removeLast(2) }
    let p = t.split(separator: ":", omittingEmptySubsequences: false)
    guard (1...2).contains(p.count), p.last!.count == (p.count == 2 ? 2 : p.last!.count), p.allSatisfy({ !$0.isEmpty && $0.count <= 2 && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
          var h = Int(p[0]), let m = p.count == 2 ? Int(p[1]) : 0, m < 60, pm != nil || p.count == 2 else { return nil }
    if pm != nil { guard (1...12).contains(h) else { return nil }; h = h % 12 + (pm! ? 12 : 0) }
    guard h < 24 else { return nil }
    return (h, m)
}

/// Seconds from `now` to the next occurrence of `spec` (local time); must be 1 minute to 24 hours.
public func secondsUntil(_ spec: String, now: Date, calendar: Calendar = .current) throws -> Int {
    guard let c = parseClock(spec) else { throw CLIError("cannot read time \"\(spec)\"; use 5pm, 5:30pm or 17:00") }
    guard let next = calendar.nextDate(after: now, matching: DateComponents(hour: c.hour, minute: c.minute, second: 0), matchingPolicy: .nextTime) else {
        throw CLIError("cannot work out when \(spec) next occurs")
    }
    let s = Int(next.timeIntervalSince(now).rounded(.up))
    guard (60...86_400).contains(s) else { throw CLIError("\(spec) is \(s < 60 ? "less than a minute" : "more than 24 hours") away; a block must last 1 minute to 24 hours") }
    return s
}

/// 12-hour, always: "5:30 pm"
public func fmt12(hour: Int, minute: Int) -> String { "\((hour + 11) % 12 + 1):\(minute < 10 ? "0" : "")\(minute) \(hour < 12 ? "am" : "pm")" }

public func fmt12(_ d: Date, calendar: Calendar = .current) -> String {
    fmt12(hour: calendar.component(.hour, from: d), minute: calendar.component(.minute, from: d))
}

/// "5:30 pm (Thu)"
public func fmtEnd(_ unix: Double, calendar: Calendar = .current) -> String {
    let d = Date(timeIntervalSince1970: unix)
    return "\(fmt12(d, calendar: calendar)) (\(dayNames[calendar.component(.weekday, from: d) - 1]))"
}

/// "HH:MM" (24 h, as the daemon stores it) -> "9:00 am"
public func fmt12(hhmm: String) -> String {
    let p = hhmm.split(separator: ":").compactMap { Int($0) }
    return p.count == 2 ? fmt12(hour: p[0], minute: p[1]) : hhmm
}

/// "mon,tue" -> [2, 3] (Foundation numbering, 1 = Sunday)
public func parseDays(_ s: String) throws -> [Int] {
    let days = try s.lowercased().split(separator: ",").map { d -> Int in
        guard let i = dayNames.firstIndex(where: { let n = $0.lowercased(); return d == n || d == fullDayNames[n]! }) else { throw CLIError("unknown day \"\(d)\"; use mon,tue,...") }
        return i + 1
    }
    guard !days.isEmpty else { throw CLIError("--days needs at least one day") }
    return Array(Set(days)).sorted()
}

public func dayName(_ weekday: Int) -> String { dayNames[(weekday - 1) % 7] }
