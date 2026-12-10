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
    static let defaultDelay = 3_600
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
    private let lock = NSLock()

    private var rec: Record?
    private var entries: [BlockEntry] = []
    private var plan = BlockPlan(pfRules: "", hostsLines: [])
    private var memState: BlockState?
    private var lastIntegrity: TimeInterval = 0
    private var pendingClear = false
    private let bypassCheck: () -> [String]
    private var warnings: [String] = []

    // ponytail: pf already carries the ProcessRunner, so none is injected separately.
    public init(clock: Clock, store: StateStore, pf: PFController, hosts: HostsController, resolver: Resolver,
                bypassCheck: @escaping () -> [String] = { [] },
                log: @escaping (String) -> Void = { FileHandle.standardError.write(Data(("jiseid: " + $0 + "\n").utf8)) }) {
        self.clock = clock; self.store = store; self.pf = pf; self.hosts = hosts; self.bypassCheck = bypassCheck; self.log = log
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
        lock.lock(); defer { lock.unlock() }
        if pendingClear { pendingClear = !clearRules() }
        guard rec != nil else { return }
        restoreStateIfMissing()
        guard let st = try? timer.status() else { log("tick: could not checkpoint state"); return }
        switch st {
        case .active:
            if clock.monotonic - lastIntegrity >= Self.integrityEvery || clock.monotonic < lastIntegrity { integrity() }
        case .expired, .none, .unreadable:
            endBlock("block ended")
        }
        if rec != nil { sync() }
    }

    /// #10 #11 #15
    private func integrity() {
        lastIntegrity = clock.monotonic
        warnings = bypassCheck()
        // Re-resolve, but only ever grow the plan: a failed lookup (offline) must not weaken the block.
        let fresh = planner.plan(entries: entries, mode: rec!.mode.engine, options: rec!.options.engine)
        let oldPf = plan.pfRules.split(separator: "\n").map(String.init)
        let extraPf = fresh.pfRules.split(separator: "\n").map(String.init).filter { !oldPf.contains($0) }
        let extraHosts = fresh.hostsLines.filter { !plan.hostsLines.contains($0) }
        do {
            if !extraPf.isEmpty || !extraHosts.isEmpty {
                plan = BlockPlan(pfRules: (oldPf + extraPf).joined(separator: "\n") + "\n", hostsLines: plan.hostsLines + extraHosts)
                try applyRules()
                log("addresses changed; rules re-applied")
                return
            }
            if !((try? pf.verify(plan.pfRules)) ?? false) { try pf.apply(plan.pfRules); log("pf rules were missing or altered; re-applied") }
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
        return Response(ok: true, state: "active", remainingSeconds: rem, mode: r.mode, entryCount: r.entries.count,
                        emergencyReadyInSeconds: r.emergencyReadyAt.map { max(0, rem - $0) }, warnings: warnings)
    }

    private func startBlock(_ raw: [String], _ mode: Mode, _ options: Options, _ duration: Int) -> Response {
        guard rec == nil else { return .fail("a block is already active") }
        guard (Self.minDuration...Self.maxDuration).contains(duration) else { return .fail("duration must be 60 seconds to 24 hours") }
        let delay = options.emergencyDelaySeconds ?? Self.defaultDelay
        guard (Self.minDuration...Self.maxDuration).contains(delay) else { return .fail("emergency delay must be 60 seconds to 24 hours") }
        guard !raw.isEmpty else { return .fail("no entries") }
        let r = Record(entries: raw, mode: mode, options: options, emergencyDelay: delay, emergencyReadyAt: nil)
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
        r.entries += raw.filter { !r.entries.contains($0) }
        do {
            let parsed = try BlockEntry.parseAll(r.entries)
            try persist(r)
            entries = parsed
            plan = planner.plan(entries: parsed, mode: .blocklist, options: r.options.engine)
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

    // MARK: internals

    private static func decode(_ d: Data?) -> Record? { d.flatMap { try? JSONDecoder().decode(Record.self, from: $0) } }

    private func adopt(_ r: Record) throws {
        entries = try BlockEntry.parseAll(r.entries)
        plan = planner.plan(entries: entries, mode: r.mode.engine, options: r.options.engine)
        rec = r
        lastIntegrity = clock.monotonic
        warnings = bypassCheck()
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
        return ok
    }
}

extension Mode { var engine: BlockMode { self == .blocklist ? .blocklist : .allowlist } }
extension Options { var engine: PlanOptions { PlanOptions(allowLocalNetworks: allowLocalNetworks, includeCommonSubdomains: includeCommonSubdomains,
                                                                  blockEncryptedDNS: blockEncryptedDNS, blockVPNSites: blockVPNSites) } }
