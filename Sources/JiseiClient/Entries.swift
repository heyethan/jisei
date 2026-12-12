import Foundation
import JiseiEngine
import JiseiShared

/// Bulk entry list (#23): one entry per line, `#` comments and blank lines ignored.
/// The daemon never opens a client-supplied path, so the list is read and checked here and travels as data.
public struct EntryReport {
    public var accepted: [String] = []
    public var duplicates = 0
    public var rejected: [(line: Int, text: String, reason: String)] = []
    /// Set when the list was cut short because the daemon or the wire would refuse the rest.
    public var truncatedReason: String?

    public init(text: String) {
        var seen = Set<BlockEntry>()
        var bytes = 0
        let budget = Frame.maxSize - 4096   // room for the rest of the request
        let text = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text   // UTF-8 BOM
        for (i, raw) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            do {
                let e = try BlockEntry.parse(line)
                guard !seen.contains(e) else { duplicates += 1; continue }
                let cost = line.utf8.count + 3 + line.utf8.filter { $0 == 0x2f }.count   // quotes, comma, JSON "\/"
                if accepted.count >= BlockEntry.maxEntries { truncatedReason = "more than \(BlockEntry.maxEntries) entries; the rest were dropped"; break }
                if bytes + cost > budget { truncatedReason = "list too large to send in one request; the rest were dropped"; break }
                seen.insert(e); bytes += cost; accepted.append(line)
            } catch { rejected.append((i + 1, line, "\(error)")) }
        }
    }

    public var summary: String {
        var out = "\(accepted.count) accepted, \(duplicates) duplicate\(duplicates == 1 ? "" : "s"), \(rejected.count) rejected"
        if let t = truncatedReason { out += "\nrefused: \(t)" }
        for r in rejected { out += "\n  line \(r.line): \(r.text.prefix(60)): \(r.reason)" }
        return out
    }
}
