import Foundation

public protocol Resolver {
    /// IPv4 and IPv6 addresses (numeric strings) for a hostname; empty when it does not resolve.
    func resolve(_ host: String) -> [String]
}

public struct SystemResolver: Resolver {
    public init() {}

    public func resolve(_ host: String) -> [String] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &res) == 0, let first = res else { return [] }
        defer { freeaddrinfo(first) }
        var out: [String] = []
        var p: UnsafeMutablePointer<addrinfo>? = first
        while let ai = p {
            var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(ai.pointee.ai_addr, ai.pointee.ai_addrlen, &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST) == 0 {
                let ip = String(cString: buf)
                // scoped link-local ("fe80::1%lo0") is not valid pf input
                if !ip.contains("%"), !out.contains(ip) { out.append(ip) }
            }
            p = ai.pointee.ai_next
        }
        return out
    }
}

public struct FakeResolver: Resolver {
    public var table: [String: [String]]
    public init(_ table: [String: [String]] = [:]) { self.table = table }
    public func resolve(_ host: String) -> [String] { table[host] ?? [] }
}
