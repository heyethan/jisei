import Foundation

public enum BlockEntryError: Error, Equatable {
    case tooManyEntries, tooLong, empty, badHostname, badAddress, badPrefix, badPort, badSyntax
}

/// One validated blocklist/allowlist entry (D5). Nothing here can carry raw pf or hosts text:
/// every field is re-derived from a parsed value, never from the input string.
public struct BlockEntry: Hashable {
    public enum Target: Hashable {
        case any                       // "*:port" only; bare "*" is rejected (as legacy)
        case host(String)              // lowercase hostname
        case wildcard(String)          // "*.x" -> the base "x"
        case ipv4(String)              // canonical dotted quad
        case ipv6(String)              // canonical inet_ntop form
    }
    public let target: Target
    public let prefix: Int?
    public let port: Int?

    public static let maxEntries = 10_000
    public static let maxLength = 300

    public static func parseAll(_ inputs: [String]) throws -> [BlockEntry] {
        guard inputs.count <= maxEntries else { throw BlockEntryError.tooManyEntries }
        return try inputs.map(parse)
    }

    public static func parse(_ raw: String) throws -> BlockEntry {
        guard raw.utf8.count <= maxLength else { throw BlockEntryError.tooLong }
        let s = raw.trimmingCharacters(in: .whitespaces).lowercased()
        guard !s.isEmpty else { throw BlockEntryError.empty }
        guard s.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value < 0x7f }) else { throw BlockEntryError.badSyntax }

        // Split "<addr>[/prefix][:port]", with "[v6]" brackets when a v6 literal carries a port.
        var addr: String, rest: Substring
        if s.hasPrefix("[") {
            guard let close = s.firstIndex(of: "]") else { throw BlockEntryError.badSyntax }
            addr = String(s[s.index(after: s.startIndex)..<close])
            rest = s[s.index(after: close)...]
            guard addr.contains(":") else { throw BlockEntryError.badAddress }
        } else if s.filter({ $0 == ":" }).count > 1 {
            // bare v6 literal: no port possible, optional /prefix
            let parts = s.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count <= 2 else { throw BlockEntryError.badSyntax }
            addr = String(parts[0])
            rest = parts.count == 2 ? Substring("/" + parts[1]) : ""
        } else {
            let cut = s.firstIndex(where: { $0 == "/" || $0 == ":" }) ?? s.endIndex
            addr = String(s[..<cut])
            rest = s[cut...]
        }

        var prefixStr: String?, portStr: String?
        if rest.hasPrefix("/") {
            let body = rest.dropFirst()
            let p = body.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            prefixStr = String(p[0])
            if p.count == 2 { portStr = String(p[1]) }
        } else if rest.hasPrefix(":") {
            portStr = String(rest.dropFirst())
        } else if !rest.isEmpty {
            throw BlockEntryError.badSyntax
        }

        let port = try portStr.map { str -> Int in
            guard (1...5).contains(str.count), str.allSatisfy(\.isASCII), str.allSatisfy(\.isNumber),
                  let n = Int(str), (1...65535).contains(n) else { throw BlockEntryError.badPort }
            return n
        }
        func prefixValue(max: Int) throws -> Int? {
            guard let p = prefixStr else { return nil }
            guard (1...3).contains(p.count), p.allSatisfy(\.isASCII), p.allSatisfy(\.isNumber),
                  let n = Int(p), (0...max).contains(n) else { throw BlockEntryError.badPrefix }
            return n
        }

        var v4 = in_addr(), v6 = in6_addr()
        if addr.contains(":") {
            guard !addr.contains("%"), inet_pton(AF_INET6, addr, &v6) == 1 else { throw BlockEntryError.badAddress }
            var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            guard inet_ntop(AF_INET6, &v6, &buf, socklen_t(buf.count)) != nil else { throw BlockEntryError.badAddress }
            return BlockEntry(target: .ipv6(String(cString: buf)), prefix: try prefixValue(max: 128), port: port)
        }
        if addr == "*" {
            guard prefixStr == nil, port != nil else { throw BlockEntryError.badSyntax }
            return BlockEntry(target: .any, prefix: nil, port: port)
        }
        if inet_pton(AF_INET, addr, &v4) == 1 {
            var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &v4, &buf, socklen_t(buf.count)) != nil else { throw BlockEntryError.badAddress }
            return BlockEntry(target: .ipv4(String(cString: buf)), prefix: try prefixValue(max: 32), port: port)
        }
        guard prefixStr == nil else { throw BlockEntryError.badPrefix }
        if addr.hasPrefix("*.") {
            let base = String(addr.dropFirst(2))
            guard isValidHostname(base) else { throw BlockEntryError.badHostname }
            return BlockEntry(target: .wildcard(base), prefix: nil, port: port)
        }
        let host = addr.hasSuffix(".") ? String(addr.dropLast()) : addr   // FQDN root dot
        guard isValidHostname(host) else { throw BlockEntryError.badHostname }
        return BlockEntry(target: .host(host), prefix: nil, port: port)
    }

    /// Lowercase LDH labels, 1-63 each, total <= 253, last label not all digits (so "1.2.3" is not a hostname).
    static func isValidHostname(_ h: String) -> Bool {
        guard !h.isEmpty, h.utf8.count <= 253 else { return false }
        let labels = h.split(separator: ".", omittingEmptySubsequences: false)
        for l in labels {
            guard (1...63).contains(l.utf8.count), l.first != "-", l.last != "-",
                  l.utf8.allSatisfy({ ($0 >= 97 && $0 <= 122) || ($0 >= 48 && $0 <= 57) || $0 == 45 }) else { return false }
        }
        return !labels.last!.utf8.allSatisfy { $0 >= 48 && $0 <= 57 }
    }
}
