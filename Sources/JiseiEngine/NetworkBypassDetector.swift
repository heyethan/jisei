import Foundation

/// Detect-and-warn only (#16): a VPN/tunnel or system proxy that is already up can carry traffic around
/// the block. Nothing here blocks anything. All output goes through `ProcessRunner`, so tests never touch the host.
public struct NetworkBypassDetector {
    let runner: ProcessRunner
    public init(runner: ProcessRunner) { self.runner = runner }

    public func warnings() -> [String] {
        var out: [String] = []
        let vpns = Self.connectedVPNs(scutilNCList: run("/usr/sbin/scutil", ["--nc", "list"]))
        if !vpns.isEmpty { out.append("VPN connected (\(vpns.joined(separator: ", "))): its traffic can get around this block.") }
        var iface = Self.defaultRouteInterface(routeGetDefault: run("/sbin/route", ["-n", "get", "default"]))
        if iface == nil { iface = Self.defaultRouteInterface(netstatInet: run("/usr/sbin/netstat", ["-rn", "-f", "inet"])) }
        if let i = iface, Self.isTunnel(i) { out.append("Default route goes over \(i), a tunnel interface: traffic may bypass this block.") }
        let proxies = Self.enabledProxies(scutilProxy: run("/usr/sbin/scutil", ["--proxy"]))
        if !proxies.isEmpty { out.append("System proxy enabled (\(proxies.joined(separator: ", "))): proxied traffic may bypass this block.") }
        return out
    }

    private func run(_ path: String, _ args: [String]) -> String {
        guard let r = try? runner.run(path, args, timeout: 5), !r.timedOut, r.exitCode == 0 else { return "" }
        return r.stdout
    }

    // MARK: parsers (pure; tested on sample text)

    /// `scutil --nc list` lines look like: `* (Connected)  <uuid> VPN (com.x.y) "Work VPN"  [VPN:com.x.y]`
    static func connectedVPNs(scutilNCList text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            guard line.contains("(Connected)") else { return nil }
            let parts = line.split(separator: "\"", omittingEmptySubsequences: false)
            return parts.count >= 3 ? String(parts[1]) : "unnamed"
        }
    }

    /// `route -n get default` has `   interface: en0`; `netstat -rn -f inet` has `default  <gw>  <flags>  <netif>`
    /// (scoped `I` rows are skipped: those are per-interface copies, not the primary route).
    static func defaultRouteInterface(routeGetDefault text: String) -> String? {
        for l in text.split(whereSeparator: \.isNewline) {
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("interface:") { return t.dropFirst("interface:".count).trimmingCharacters(in: .whitespaces) }
        }
        return nil
    }
    static func defaultRouteInterface(netstatInet text: String) -> String? {
        for l in text.split(whereSeparator: \.isNewline) {
            let c = l.split(whereSeparator: \.isWhitespace)
            if c.count >= 4, c[0] == "default", !c[2].contains("I") { return String(c[3]) }
        }
        return nil
    }
    static func isTunnel(_ iface: String) -> Bool { ["utun", "ipsec", "ppp"].contains { iface.hasPrefix($0) } }

    /// `scutil --proxy` dictionary dump: `HTTPEnable : 1`
    static func enabledProxies(scutilProxy text: String) -> [String] {
        let keys = [("HTTPEnable", "HTTP"), ("HTTPSEnable", "HTTPS"), ("SOCKSEnable", "SOCKS"), ("ProxyAutoConfigEnable", "auto-config")]
        var on: [String] = []
        for l in text.split(whereSeparator: \.isNewline) {
            let kv = l.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if kv.count == 2, kv[1] == "1", let k = keys.first(where: { $0.0 == kv[0] }) { on.append(k.1) }
        }
        return on
    }
}
