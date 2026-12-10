import Foundation
import CryptoKit

public enum HostsError: Error, Equatable { case badLine }

/// Owns one marked block in a hosts file; every other line is preserved byte for byte.
public struct HostsController {
    public static let begin = "# BEGIN JISEI"
    public static let end = "# END JISEI"
    public let path: URL

    public init(path: URL) { self.path = path }

    private func read() -> [String] {
        guard let s = try? String(contentsOf: path, encoding: .utf8) else { return [] }
        var lines = s.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    private func write(_ lines: [String]) throws {
        let perms = (try? FileManager.default.attributesOfItem(atPath: path.path)[.posixPermissions]) ?? 0o644
        let text = lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
        try Data(text.utf8).write(to: path, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: perms], ofItemAtPath: path.path)
    }

    private static func strip(_ lines: [String]) -> [String] {
        var out: [String] = [], inside = false
        for l in lines {
            if l == begin { inside = true } else if l == end { inside = false } else if !inside { out.append(l) }
        }
        return out
    }

    public func apply(_ block: [String]) throws {
        guard block.allSatisfy({ !$0.contains("\n") && !$0.hasPrefix("#") }) else { throw HostsError.badLine }
        try write(Self.strip(read()) + [Self.begin] + block + [Self.end])
    }

    /// Idempotent; leaves the file untouched when no block is present.
    public func remove() throws {
        let cur = read()
        let stripped = Self.strip(cur)
        if stripped != cur { try write(stripped) }
    }

    /// #11: SHA-256 of the lines between the markers equals that of `expected`, so deleted or edited entries fail.
    public func verify(_ expected: [String]) -> Bool {
        let lines = read()
        guard lines.filter({ $0 == Self.begin }).count == 1, lines.filter({ $0 == Self.end }).count == 1,
              let b = lines.firstIndex(of: Self.begin), let e = lines.firstIndex(of: Self.end), b < e else { return false }
        func digest(_ l: [String]) -> SHA256.Digest { SHA256.hash(data: Data(l.joined(separator: "\n").utf8)) }
        return digest(Array(lines[(b + 1)..<e])) == digest(expected)
    }
}
