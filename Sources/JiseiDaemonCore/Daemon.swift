import Foundation
import JiseiEngine
import JiseiShared

/// Block lifecycle with no transport. A request can only start, lengthen, add to, or (after a
/// delay and a typed phrase) emergency-end a block; there is no shorten/stop/remove (#85, #46).
///
/// Limits (documented, not fixed): root can always defeat any of this (kill the daemon, edit pf/hosts,
/// delete state while the daemon is down). While running, deleted/corrupt state files are rewritten
/// from memory. A fresh process that finds NO or UNREADABLE state has no plan to restore, so it fails
/// open: rules are cleared and the event is logged (#47).
public final class Daemon {
    static let minDuration = 60, maxDuration = 86_400
    static let defaultDelay = 3_600, gentleDelay = 120
    static let integrityEvery: TimeInterval = 15

    struct Record: Codable {
        var entries: [String]
        var mode: Mode
        var options: Options
        var emergencyDelay: Int
        /// Emergency exit is confirmable once the block's remaining time drops to this value.
        var emergencyReadyAt: Double?
    }

    private let clock: Clock, store: StateStore, timer: TimerKeeper
    private let pf: PFController, hosts: HostsController, planner: BlockPlanner
    private let log: (String) -> Void
    private let calendar: Calendar
    private let schedulesFile: URL
    private var schedules: [Schedule]
    /// Start instant of the window each schedule last fired for, so an emergency exit is not undone next tick.
    private var fired: [String: Date] = [:]
    private let lock = NSLock()

    private var rec: Record?
    private var entries: [BlockEntry] = []
    private var plan = BlockPlan(pfRules: "", hostsLines: [])
    private var memState: BlockState?
    private var lastIntegrity: TimeInterval = 0
    private var pendingClear = false
    private let bypassCheck: () -> [String]
    private let systemDNS: () -> SystemDNS
    /// Grow-only like the plan: a failed re-read of the system DNS config must not start blocking the resolver mid-block.
    private var dnsExempt = SystemDNS()
    private var warnings: [String] = []

    // ponytail: pf already carries the ProcessRunner, so none is injected separately.
    public init(clock: Clock, store: StateStore, pf: PFController, hosts: HostsController, resolver: Resolver,
                bypassCheck: @escaping () -> [String] = { [] }, systemDNS: @escaping () -> SystemDNS = { SystemDNS() }, calendar: Calendar = .current,
                log: @escaping (String) -> Void = { FileHandle.standardError.write(Data(("jiseid: " + $0 + "\n").utf8)) }) {
        self.clock = clock; self.store = store; self.pf = pf; self.hosts = hosts; self.bypassCheck = bypassCheck; self.systemDNS = systemDNS; self.log = log
        self.calendar = calendar
        schedulesFile = store.paths[0].deletingLastPathComponent().appendingPathComponent("schedules.json")
        schedules = (try? Data(contentsOf: schedulesFile)).flatMap { try? JSONDecoder().decode([Schedule].self, from: $0) } ?? []
        timer = TimerKeeper(clock: clock, store: store)
        planner = BlockPlanner(resolver: resolver)
    }

    // MARK: boot (#74)

    /// Call once at process start.
    public func start() {
        lock.lock(); defer { lock.unlock() }
        switch try? timer.status() {
        case .active?:
            if case .state(let s) = store.load(), let r = Self.decode(s.meta), (try? adopt(r)) != nil {
                memState = s
                do { try applyRules(); log("resumed block, rules re-applied") }
                catch { log("resume: applying rules failed (\(error)); integrity pass will retry"); lastIntegrity = -.infinity }
            } else {
                endBlock("active state has no usable plan; failing open")
            }
        case .none?: endBlock("no block at startup; making sure rules are clear")
        case .expired?: endBlock("block expired while daemon was down")
        case .unreadable?, nil: endBlock("state unreadable at startup and no plan in memory; failing open")
        }
    }

    // MARK: tick (1 s)

    public func tick() {
        // L6: re-resolution can take seconds; do it before taking the lock so requests are never stuck behind it.
        lock.lock()
        let due = rec != nil && (clock.monotonic - lastIntegrity >= Self.integrityEvery || clock.monotonic < lastIntegrity)
        let job = due ? (entries, rec!.mode.engine, engineOptions(rec!.options, refreshDNS: true)) : nil
        lock.unlock()
        let fresh = job.map { planner.plan(entries: $0.0, mode: $0.1, options: $0.2) }
        lock.lock(); defer { lock.unlock() }
        if pendingClear { pendingClear = !clearRules() }
        guard rec != nil else { fireSchedules(); return }
        restoreStateIfMissing()
        guard let st = try? timer.status() else { log("tick: could not checkpoint state"); return }
        switch st {
        case .active:
            if clock.monotonic - lastIntegrity >= Self.integrityEvery || clock.monotonic < lastIntegrity { integrity(fresh) }
        case .expired, .none, .unreadable:
            endBlock("block ended")
        }
        if rec != nil { sync() }
    }

    /// #10 #11 #15
    private func integrity(_ resolved: BlockPlan?) {
        lastIntegrity = clock.monotonic
        let fresh = resolved ?? planner.plan(entries: entries, mode: rec!.mode.engine, options: engineOptions(rec!.options, refreshDNS: true))
        warnings = currentWarnings(rec!.mode, rec!.options)
        // Re-resolved, but only ever grow the plan: a failed lookup (offline) must not weaken the block.
        let merged = BlockPlan.union(plan.pfRules, fresh.pfRules)
        let extraHosts = fresh.hostsLines.filter { !plan.hostsLines.contains($0) }
        do {
            if merged != plan.pfRules || !extraHosts.isEmpty {
                plan = BlockPlan(pfRules: merged, hostsLines: plan.hostsLines + extraHosts)
                try applyRules()
                log("addresses changed; rules re-applied")
                return
            }
            let problem: String? = { do { return try pf.diagnose(plan.pfRules) } catch { return "pfctl could not be read: \(error)" } }()
            if let why = problem { try pf.apply(plan.pfRules); log("pf rules were missing or altered (\(why)); re-applied") }
            if !hosts.verify(plan.hostsLines) { try hosts.apply(plan.hostsLines); log("hosts block was missing or altered; re-applied") }
        } catch { log("integrity: re-apply failed (\(error)); will retry") ; lastIntegrity = -.infinity }
    }

    // MARK: requests

    public func handle(_ request: Request) -> Response {
        lock.lock(); defer { lock.unlock() }
        if rec != nil {
            restoreStateIfMissing()
            if case .expired? = try? timer.status() { endBlock("block ended") }
        }
        switch request {
        case .status: return statusResponse()
        case .startBlock(let raw, let mode, let options, let duration): return startBlock(raw, mode, options, duration)
        case .previewBlock(let raw, let mode, let options, let duration): return preview(raw, mode, options, duration)
        case .addSchedule(let s): return addSchedule(s)
        case .listSchedules: return Response(ok: true, schedules: schedules)
        case .removeSchedule(let name): return removeSchedule(name)
        case .extendBlock(let seconds): return extend(seconds)
        case .addEntries(let raw): return addEntries(raw)
        case .requestEmergencyExit: return requestEmergency()
        case .confirmEmergencyExit(let phrase): return confirmEmergency(phrase)
        }
    }

    private func remaining() -> TimeInterval? {
        if case .active(let r)? = try? timer.status() { return r }
        return nil
    }

    private func statusResponse() -> Response {
        guard let r = rec, let rem = remaining() else { return Response(ok: true) }
        // The reply must fit one frame: echo entries up to a byte budget; entryCount stays the true total.
        var budget = Frame.maxSize / 2
        let shown = Array(r.entries.prefix { budget -= $0.utf8.count + 4; return budget > 0 })
        return Response(ok: true, state: "active", remainingSeconds: rem, mode: r.mode, entryCount: r.entries.count,
                        emergencyReadyInSeconds: r.emergencyReadyAt.map { max(0, rem - $0) }, warnings: warnings,
                        endsAt: clock.wall.timeIntervalSince1970 + rem, strictness: r.options.strictness, entries: shown)
    }

    private struct Refusal: Error { var message: String }

    private func prepare(_ raw: [String], _ mode: Mode, _ options: Options, _ duration: Int) throws -> Record {
        guard (Self.minDuration...Self.maxDuration).contains(duration) else { throw Refusal(message: "duration must be 60 seconds to 24 hours") }
        let delay = options.emergencyDelaySeconds ?? (options.strictness == .gentle ? Self.gentleDelay : Self.defaultDelay)
        guard (Self.minDuration...Self.maxDuration).contains(delay) else { throw Refusal(message: "emergency delay must be 60 seconds to 24 hours") }
        guard !raw.isEmpty else { throw Refusal(message: "no entries") }
        return Record(entries: raw, mode: mode, options: options, emergencyDelay: delay, emergencyReadyAt: nil)
    }

    private func preview(_ raw: [String], _ mode: Mode, _ options: Options, _ duration: Int) -> Response {
        guard rec == nil else { return .fail("a block is already active") }
        do {
            let r = try prepare(raw, mode, options, duration)
            let parsed = try BlockEntry.parseAll(r.entries)
            let p = planner.plan(entries: parsed, mode: mode.engine, options: engineOptions(options, refreshDNS: true))
            return Response(ok: true, state: "preview", remainingSeconds: Double(duration), mode: mode, entryCount: raw.count, warnings: currentWarnings(mode, options, parsed),
                            endsAt: clock.wall.timeIntervalSince1970 + Double(duration), strictness: options.strictness,
                            pfRuleCount: p.pfRules.split(separator: "\n").filter { !$0.hasPrefix("#") && !$0.hasPrefix("table") }.count, hostsLineCount: p.hostsLines.count)
        } catch let e as Refusal { return .fail(e.message) } catch { return .fail("invalid entries: \(error)") }
    }

    private func startBlock(_ raw: [String], _ mode: Mode, _ options: Options, _ duration: Int) -> Response {
        guard rec == nil else { return .fail("a block is already active") }
        let r: Record
        do { r = try prepare(raw, mode, options, duration) } catch let e as Refusal { return .fail(e.message) } catch { return .fail("\(error)") }
        do {
            try adopt(r)
            try timer.start(duration: TimeInterval(duration), meta: JSONEncoder().encode(r))
            sync()
            try applyRules()
        } catch {
            if rec != nil { endBlock("start failed: \(error)") }
            return .fail("could not start block: \(error)")
        }
        return statusResponse()
    }

    /// #85: every reject path returns before any state is touched.
    private func extend(_ seconds: Int) -> Response {
        guard var r = rec, let rem = remaining() else { return .fail("no active block") }
        guard seconds > 0 else { return .fail("extension must be positive") }
        guard rem + Double(seconds) <= Double(Self.maxDuration) else { return .fail("block would exceed 24 hours") }
        r.emergencyReadyAt = r.emergencyReadyAt.map { $0 + Double(seconds) }
        do { try persist(r, extendBy: TimeInterval(seconds)) } catch { return .fail("could not save state: \(error)") }
        return statusResponse()
    }

    private func addEntries(_ raw: [String]) -> Response {
        guard var r = rec, remaining() != nil else { return .fail("no active block") }
        guard r.mode == .blocklist else { return .fail("entries can only be added to a blocklist block") }
        do {
            var parsed = try BlockEntry.parseAll(r.entries)
            for e in raw {
                let b = try BlockEntry.parse(e)
                if !parsed.contains(b) { parsed.append(b); r.entries.append(e) }
            }
            guard parsed.count <= BlockEntry.maxEntries else { throw BlockEntryError.tooManyEntries }
            try persist(r)
            entries = parsed
            plan = planner.plan(entries: parsed, mode: .blocklist, options: engineOptions(r.options))
            warnings = currentWarnings(.blocklist, r.options)
        } catch { return .fail("could not add entries: \(error)") }
        do { try applyRules() } catch { log("addEntries: apply failed (\(error)); integrity pass will retry"); lastIntegrity = -.infinity }
        return statusResponse()
    }

    private func requestEmergency() -> Response {
        guard var r = rec, let rem = remaining() else { return .fail("no active block") }
        if r.emergencyReadyAt == nil {   // asking again never restarts the countdown
            r.emergencyReadyAt = rem - Double(r.emergencyDelay)
            do { try persist(r) } catch { return .fail("could not save state: \(error)") }
        }
        return statusResponse()
    }

    private func confirmEmergency(_ phrase: String) -> Response {
        guard let r = rec, let rem = remaining() else { return .fail("no active block") }
        guard let ready = r.emergencyReadyAt else { return .fail("emergency exit was not requested") }
        guard rem <= ready else { return .fail("too early: \(Int((rem - ready).rounded(.up))) seconds left on the delay") }
        guard phrase == Constants.emergencyPhrase else { return .fail("the phrase does not match") }
        endBlock("emergency exit confirmed")
        return Response(ok: true)
    }

    // MARK: schedules (#30)

    private func saveSchedules(_ new: [Schedule]) -> Bool {
        do { try JSONEncoder().encode(new).write(to: schedulesFile, options: .atomic); schedules = new; return true }
        catch { log("could not save schedules: \(error)"); return false }
    }

    private static func hhmm(_ s: String) -> (Int, Int)? {
        let p = s.split(separator: ":", omittingEmptySubsequences: false)
        guard p.count == 2, p[0].count == 2, p[1].count == 2, (p[0] + p[1]).allSatisfy({ $0.isASCII && $0.isNumber }), let h = Int(p[0]), let m = Int(p[1]), h < 24, m < 60 else { return nil }
        return (h, m)
    }

    private func addSchedule(_ s: Schedule) -> Response {
        guard isValidName(s.name) else { return .fail("schedule name: 1-64 letters, digits, space, _ or -") }
        guard !s.weekdays.isEmpty, s.weekdays.allSatisfy({ (1...7).contains($0) }) else { return .fail("weekdays must be 1-7") }
        guard Self.hhmm(s.start) != nil else { return .fail("start must be HH:MM") }
        do {
            _ = try BlockEntry.parseAll(s.entries)
            _ = try prepare(s.entries, s.mode, s.options, s.durationSeconds)
        } catch let e as Refusal { return .fail(e.message) } catch { return .fail("invalid entries: \(error)") }
        let exists = schedules.contains { $0.name == s.name }
        if exists && rec != nil { return .fail("a schedule cannot be edited while a block is active") }
        guard saveSchedules(schedules.filter { $0.name != s.name } + [s]) else { return .fail("could not save schedule") }
        return Response(ok: true, schedules: schedules)
    }

    private func removeSchedule(_ name: String) -> Response {
        guard rec == nil else { return .fail("a schedule cannot be removed while a block is active") }
        guard schedules.contains(where: { $0.name == name }) else { return .fail("no such schedule") }
        guard saveSchedules(schedules.filter { $0.name != name }) else { return .fail("could not save schedules") }
        return Response(ok: true, schedules: schedules)
    }

    /// Called every tick while no block runs. Covers both "start time just passed" and "daemon came up inside a window".
    private func fireSchedules() {
        let now = clock.wall
        for s in schedules {
            guard let (h, m) = Self.hhmm(s.start) else { continue }
            for back in 0...1 {   // today's window, or yesterday's still running past midnight
                guard let day = calendar.date(byAdding: .day, value: -back, to: now),
                      let begin = calendar.date(bySettingHour: h, minute: m, second: 0, of: day),
                      s.weekdays.contains(calendar.component(.weekday, from: begin)), begin <= now, fired[s.name] != begin else { continue }
                // Just opened (first ticks): full length, so a 60 s schedule still fires; ends up to 10 s late (fail-strict).
                // Joined mid-window (restart): remaining part only, skipped if under the 60 s minimum.
                let late = now.timeIntervalSince(begin)
                let dur = late < 10 ? s.durationSeconds : Int(Double(s.durationSeconds) - late)
                guard dur >= Self.minDuration else { continue }
                fired[s.name] = begin
                let r = startBlock(s.entries, s.mode, s.options, dur)
                log("schedule \(s.name): \(r.ok ? "started" : "could not start (\(r.error ?? "?"))")")
                return
            }
        }
    }

    // MARK: internals

    private static func decode(_ d: Data?) -> Record? { d.flatMap { try? JSONDecoder().decode(Record.self, from: $0) } }

    private func adopt(_ r: Record) throws {
        entries = try BlockEntry.parseAll(r.entries)
        dnsExempt = SystemDNS()
        plan = planner.plan(entries: entries, mode: r.mode.engine, options: engineOptions(r.options, refreshDNS: true))
        rec = r
        lastIntegrity = clock.monotonic
        warnings = currentWarnings(r.mode, r.options)
    }

    /// `Options.engine` plus the system's encrypted-DNS servers (L5). Exemptions only ever accumulate while a block runs.
    private func engineOptions(_ o: Options, refreshDNS: Bool = false) -> PlanOptions {
        if refreshDNS {
            let s = systemDNS()
            dnsExempt.addresses += s.addresses.filter { !dnsExempt.addresses.contains($0) }
            dnsExempt.hostnames += s.hostnames.filter { !dnsExempt.hostnames.contains($0) }
        }
        var p = o.engine
        p.exemptAddresses = Set(dnsExempt.addresses); p.exemptHostnames = Set(dnsExempt.hostnames)
        return p
    }

    /// Bypass-detector findings, the left-unblocked system DNS notice (L5), and over-wide ranges in blocklist mode (W).
    private func currentWarnings(_ mode: Mode, _ o: Options, _ parsed: [BlockEntry]? = nil) -> [String] {
        var w = bypassCheck()
        guard mode == .blocklist else { return w }
        if o.blockEncryptedDNS, !dnsExempt.addresses.isEmpty {
            w.append("system encrypted DNS (\(dnsExempt.addresses.joined(separator: ", "))) left unblocked so name resolution keeps working")
        }
        for e in parsed ?? entries {
            switch e.target {
            case .ipv4(let a) where (e.prefix ?? 32) < 8, .ipv6(let a) where (e.prefix ?? 128) < 16:
                let n = "\(a)/\(e.prefix!)"
                w.append(e.prefix == 0 ? "\(n) blocks the entire internet for the whole block; allowlist mode is the tool for blocking everything"
                                       : "\(n) blocks a very wide range of the internet for the whole block; check it is what you meant")
            default: break
            }
        }
        return w
    }

    private func applyRules() throws {
        try pf.apply(plan.pfRules)
        try hosts.apply(plan.hostsLines)
    }

    private func persist(_ r: Record, extendBy ext: TimeInterval = 0) throws {
        guard case .state(var s) = store.load() else { throw CocoaError(.fileNoSuchFile) }
        s.remaining += ext; s.endWall += ext
        s.meta = try JSONEncoder().encode(r)
        try store.save(s)
        memState = s; rec = r
    }

    private func sync() { if case .state(let s) = store.load() { memState = s } }

    /// State files deleted or corrupted while running are rewritten from memory.
    private func restoreStateIfMissing() {
        if case .state = store.load() { return }
        guard let m = memState else { return }
        do { try store.save(m); log("state files were missing or unreadable; rewritten from memory") }
        catch { log("could not rewrite state: \(error)") }
    }

    private func endBlock(_ why: String) {
        log(why)
        rec = nil; entries = []; memState = nil; warnings = []
        for p in store.paths { try? FileManager.default.removeItem(at: p) }
        pendingClear = !clearRules()
    }

    private func clearRules() -> Bool {
        var ok = true
        do { try pf.clear() } catch { log("pf clear failed: \(error)"); ok = false }
        do { try hosts.remove() } catch { log("hosts remove failed: \(error)"); ok = false }
        // L5: after pf blocked the resolver, mDNSResponder can stay wedged; best effort, never fails the clear.
        _ = try? pf.runner.run("/usr/bin/killall", ["-HUP", "mDNSResponder"], timeout: 5)
        return ok
    }
}

extension Mode { var engine: BlockMode { self == .blocklist ? .blocklist : .allowlist } }
extension Options { var engine: PlanOptions { PlanOptions(allowLocalNetworks: allowLocalNetworks, includeCommonSubdomains: includeCommonSubdomains,
                                                                  blockEncryptedDNS: blockEncryptedDNS, blockVPNSites: blockVPNSites) } }
