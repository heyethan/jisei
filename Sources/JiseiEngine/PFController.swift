import Foundation

public enum PFError: Error, Equatable {
    case dryRunFailed(String), loadFailed(String), enableFailed(String), clearFailed(String), unreadableToken
}

/// Loads planner-built rules into one sub-anchor and enables pf by token (D2/D7).
/// Never runs `pfctl -d`, `-F states` or `-f /etc/pf.conf` (#90).
public struct PFController {
    public let anchor: String
    public let pfctl: String
    public let runner: ProcessRunner
    public let tokenFile: URL
    // Named so recovery globs on the token file ("jisei-test-pf-token.*") never match it.
    var rulesFile: URL { tokenFile.deletingLastPathComponent().appendingPathComponent("rules-" + tokenFile.lastPathComponent) }

    public init(anchor: String, pfctl: String = "/sbin/pfctl", runner: ProcessRunner, tokenFile: URL) {
        self.anchor = anchor
        self.pfctl = pfctl
        self.runner = runner
        self.tokenFile = tokenFile
    }

    private func pf(_ args: [String]) throws -> ProcessResult { try runner.run(pfctl, args, timeout: 15) }

    func storedToken() -> String? {
        guard let t = try? String(contentsOf: tokenFile, encoding: .utf8) else { return nil }
        let s = t.trimmingCharacters(in: .whitespacesAndNewlines)
        return !s.isEmpty && s.allSatisfy(\.isNumber) ? s : nil
    }

    private func enabled() throws -> Bool { try pf(["-s", "info"]).stdout.contains("Status: Enabled") }

    /// Safe to call again with fresh rules (re-resolution, re-apply after `verify()` fails).
    public func apply(_ rules: String) throws {
        // pfctl cannot read stdin through ProcessRunner, so rules go through a 0600 file next to the token file.
        try Data(rules.utf8).write(to: rulesFile, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: rulesFile.path)
        let dry = try pf(["-n", "-a", anchor, "-f", rulesFile.path])
        guard dry.exitCode == 0 else { throw PFError.dryRunFailed(dry.stderr) }
        let load = try pf(["-a", anchor, "-f", rulesFile.path])
        guard load.exitCode == 0 else { throw PFError.loadFailed(load.stderr) }
        // `-f` does not reliably replace the contents of a `persist` table that already exists in the anchor (stale members survive
        // a restart or a re-resolution), so pin each planned table to exactly the planned set. `-T replace` is atomic per table.
        let listFile = rulesFile.deletingLastPathComponent().appendingPathComponent("table-" + tokenFile.lastPathComponent)
        defer { try? FileManager.default.removeItem(at: listFile) }
        for t in BlockPlan.tables(in: rules) {
            try Data((t.members.joined(separator: "\n") + "\n").utf8).write(to: listFile, options: .atomic)
            let rep = try pf(["-a", anchor, "-t", t.name, "-T", "replace", "-f", listFile.path])
            guard rep.exitCode == 0 else { throw PFError.loadFailed(rep.stderr) }
        }

        if storedToken() != nil, try enabled() { return }
        let e = try pf(["-E"])
        guard e.exitCode == 0, let token = Self.parseToken(e.stdout + "\n" + e.stderr) else {
            throw PFError.enableFailed(e.stderr)
        }
        try Data(token.utf8).write(to: tokenFile, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokenFile.path)
    }

    public func clear() throws {
        let f = try pf(["-a", anchor, "-F", "all"])
        guard f.exitCode == 0 else { throw PFError.clearFailed(f.stderr) }
        if let t = storedToken() {
            // Anchor is already flushed; a stale token (e.g. after reboot) must not wedge the clear.
            _ = try? pf(["-X", t])
        }
        try? FileManager.default.removeItem(at: tokenFile)
        try? FileManager.default.removeItem(at: rulesFile)
    }

    /// #10 + L4: pf is enabled, the anchor still holds rules, and every planned table is referenced by them and holds exactly
    /// the planned addresses. Never compares rule counts or text: pfctl's optimizer rewrites those. Caller re-applies on false.
    public func verify(_ rules: String) throws -> Bool { try diagnose(rules) == nil }

    /// nil when intact; otherwise why not (enabled? rules empty? which table is missing/extra, counts + up to 3 sample addresses).
    public func diagnose(_ rules: String) throws -> String? {
        guard try enabled() else { return "pf is not enabled" }
        let r = try pf(["-a", anchor, "-s", "rules"])
        guard r.exitCode == 0 else { return "pfctl -s rules failed (exit \(r.exitCode)): \(r.stderr)" }
        guard Self.ruleCount(r.stdout) > 0 else { return "anchor has no rules" }
        for t in BlockPlan.tables(in: rules) {
            guard r.stdout.contains("<\(t.name)>") else { return "no rule references table <\(t.name)>" }
            let shown = try pf(["-a", anchor, "-t", t.name, "-T", "show"])
            guard shown.exitCode == 0 else { return "table <\(t.name)> unreadable (exit \(shown.exitCode)): \(shown.stderr)" }
            let have = Set(shown.stdout.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }), want = Set(t.members)
            if have != want {
                func sample(_ s: Set<String>) -> String { "\(s.count) [\(s.sorted().prefix(3).joined(separator: ", "))]" }
                return "table <\(t.name)> differs: missing \(sample(want.subtracting(have))), extra \(sample(have.subtracting(want)))"
            }
        }
        return nil
    }

    static func ruleCount(_ text: String) -> Int {
        text.split(separator: "\n").filter { $0.hasPrefix("block") || $0.hasPrefix("pass") }.count
    }

    static func parseToken(_ out: String) -> String? {
        for line in out.split(separator: "\n") where line.hasPrefix("Token : ") {
            let t = line.dropFirst("Token : ".count).trimmingCharacters(in: .whitespaces)
            if !t.isEmpty, t.allSatisfy(\.isNumber) { return t }
        }
        return nil
    }
}
