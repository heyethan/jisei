import Foundation
import JiseiEngine

/// Bulk entry list (#23): one entry per line, `#` comments and blank lines ignored.
/// The daemon never opens a client-supplied path, so the list is read and checked here and travels as data.
public struct EntryReport {
    public var accepted: [String] = []
    public var duplicates = 0
    public var rejected: [(line: Int, text: String, reason: String)] = []

    public init(text: String) {
        var seen = Set<BlockEntry>()
        for (i, raw) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            do {
                if seen.insert(try BlockEntry.parse(line)).inserted { accepted.append(line) } else { duplicates += 1 }
            } catch { rejected.append((i + 1, line, "\(error)")) }
        }
    }

    public var summary: String {
        var out = "\(accepted.count) accepted, \(duplicates) duplicate\(duplicates == 1 ? "" : "s"), \(rejected.count) rejected"
        for r in rejected { out += "\n  line \(r.line): \(r.text.prefix(60)): \(r.reason)" }
        return out
    }
}
