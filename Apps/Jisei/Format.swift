import Foundation

/// SF Symbol shown above the countdown (SelfControl used a skull). Swap here.
enum Glyph { static let timer = "hourglass" }

enum Duration {
    /// Slider stops in minutes: fine steps for short blocks, coarser up to 24 h.
    static let stops: [Int] = [1] + Array(stride(from: 5, through: 60, by: 5)) + Array(stride(from: 75, through: 240, by: 15)) + Array(stride(from: 270, through: 1440, by: 30))

    static func index(ofMinutes m: Int) -> Int { stops.firstIndex(of: m) ?? stops.firstIndex(of: 60)! }

    /// "1 hour 30 minutes"
    static func label(minutes m: Int) -> String {
        let h = m / 60, r = m % 60
        var parts: [String] = []
        if h > 0 { parts.append("\(h) hour\(h == 1 ? "" : "s")") }
        if r > 0 { parts.append("\(r) minute\(r == 1 ? "" : "s")") }
        return parts.joined(separator: " ")
    }

    /// "1:42:10"
    static func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded(.up)))
        return String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60)
    }
}
