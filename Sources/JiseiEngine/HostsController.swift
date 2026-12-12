import Foundation
import CryptoKit

public enum HostsError: Error, Equatable { case badLine }

/// Owns one marked block in a hosts file; every other line is preserved byte for byte.
public struct HostsController {
    public static let begin = "# BEGIN JISEI"
    public static let end = "# END JISEI"
    public let path: URL

    public init(path: URL) { self.path = path }

    /// ISO-8859-1 maps every byte to one character, so a hosts file that is not valid UTF-8 round-trips unchanged.
    /// `newline` is whether the file ended with one (a missing or empty file counts as yes).
    private func read() -> (lines: [String], newline: Bool) {
        guard let d = try? Data(contentsOf: path), let s = String(data: d, encoding: .isoLatin1) else { return ([], true) }
        var lines = s.components(separatedBy: "\n")
        let newline = lines.last == ""
        if newline { lines.removeLast() }
        return (lines, newline || lines.isEmpty)
    }

    private func write(_ lines: [String], newline: Bool) throws {
        let perms = (try? FileManager.default.attributesOfItem(atPath: path.path)[.posixPermissions]) ?? 0o644
        let text = lines.isEmpty ? "" : lines.joined(separator: "\n") + (newline ? "\n" : "")
        guard let data = text.data(using: .isoLatin1) else { throw HostsError.badLine }
        try data.write(to: path, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: perms], ofItemAtPath: path.path)
    }

    /// A marker line, tolerating a trailing CR or spaces (CRLF conversion by an editor or another tool).
    private static func isMarker(_ l: String, _ m: String) -> Bool { l.hasPrefix(m) && l.dropFirst(m.count).allSatisfy(\.isWhitespace) }

    private static func strip(_ lines: [String]) -> [String] {
        var out: [String] = [], inside = false
        for (i, l) in lines.enumerated() {
            if isMarker(l, begin) {
                // An unterminated BEGIN drops only itself; the user's lines after it stay.
                inside = lines[(i + 1)...].contains { isMarker($0, end) }
            } else if isMarker(l, end) { inside = false } else if !inside { out.append(l) }
        }
        return out
    }

    public func apply(_ block: [String]) throws {
        guard block.allSatisfy({ !$0.contains("\n") && !$0.hasPrefix("#") }) else { throw HostsError.badLine }
        let cur = read()
        try write(Self.strip(cur.lines) + [Self.begin] + block + [Self.end], newline: cur.newline)
    }

    /// Idempotent; leaves the file untouched when no block is present.
    public func remove() throws {
        let cur = read()
        let stripped = Self.strip(cur.lines)
        if stripped != cur.lines { try write(stripped, newline: cur.newline) }
    }

    /// #11: SHA-256 of the lines between the markers equals that of `expected`, so deleted or edited entries fail.
    public func verify(_ expected: [String]) -> Bool {
        let lines = read().lines
        guard lines.filter({ Self.isMarker($0, Self.begin) }).count == 1, lines.filter({ Self.isMarker($0, Self.end) }).count == 1,
              let b = lines.firstIndex(where: { Self.isMarker($0, Self.begin) }), let e = lines.firstIndex(where: { Self.isMarker($0, Self.end) }), b < e else { return false }
        func digest(_ l: [String]) -> SHA256.Digest { SHA256.hash(data: Data(l.joined(separator: "\n").utf8)) }
        return digest(Array(lines[(b + 1)..<e])) == digest(expected)
    }
}
