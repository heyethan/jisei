import SwiftUI
import JiseiClient
import JiseiShared

/// In-memory stand-in for the daemon (JISEI_DEMO=1), so screenshots need no daemon.
final class DemoDaemon: @unchecked Sendable {
    private let lock = NSLock()
    private var endsAt: Date?
    private(set) var entries: [String] = {
        // demo-only (JISEI_DEMO): JISEI_DEMO_ENTRIES_FILE = one entry per line, for screenshots of long or large lists
        if let f = ProcessInfo.processInfo.environment["JISEI_DEMO_ENTRIES_FILE"], let t = try? String(contentsOfFile: f, encoding: .utf8) {
            return t.split(whereSeparator: \.isNewline).map(String.init)
        }
        return ["news.example", "video.example", "social.example", "*.feed.example", "chat.example", "shop.example",
                                "games.example", "forum.example", "clips.example", "stream.example", "photos.example", "podcasts.example"]
    }()
    private let warnings: [String] = {   // demo-only: JISEI_DEMO_WARNINGS_FILE = one warning per line
        ProcessInfo.processInfo.environment["JISEI_DEMO_WARNINGS_FILE"].flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }
            .map { $0.split(whereSeparator: \.isNewline).map(String.init) } ?? []
    }()
    private var emergencyAt: Date?

    init(running: Bool) { if running { endsAt = Date().addingTimeInterval(ProcessInfo.processInfo.environment["JISEI_DEMO_SECONDS"].flatMap(Double.init) ?? 1 * 3600 + 42 * 60 + 10) } }

    func handle(_ r: Request) -> Response {
        lock.lock(); defer { lock.unlock() }
        switch r {
        case .startBlock(_, _, _, let d): endsAt = Date().addingTimeInterval(Double(d))
        case .extendBlock(let s): endsAt = endsAt?.addingTimeInterval(Double(s))
        case .addEntries(let e): entries += e
        case .requestEmergencyExit: emergencyAt = Date().addingTimeInterval(3600)
        case .confirmEmergencyExit: endsAt = nil
        default: break
        }
        if let e = endsAt, e > Date() {
            return Response(ok: true, state: "active", remainingSeconds: e.timeIntervalSinceNow, mode: .blocklist, entryCount: entries.count,
                            emergencyReadyInSeconds: emergencyAt.map { max(0, $0.timeIntervalSinceNow) }, warnings: warnings, endsAt: e.timeIntervalSince1970, strictness: .locked, entries: entries)
        }
        endsAt = nil
        return Response(ok: true)
    }
}

/// The one window shows exactly one of these. `.home` is the main screen: idle or running, chosen from `isRunning`.
enum Screen: Equatable { case home, running, blocklist, add, extend, emergency }

/// How the next screen change animates (read by the leaving view too, so it is set a tick before the change).
enum Motion { case fade, push, back }

@MainActor @Observable
final class AppModel {
    typealias Transport = @Sendable (Request) throws -> Response

    let isDemo: Bool
    private let transport: Transport
    private let store: ProfileStore?
    let listName: String

    var entries: [String]
    var mode: Mode
    var options: Options
    var stopIndex = Double(Duration.index(ofMinutes: 60))

    var isRunning = false
    /// What the daemon is actually blocking (from status); nil when idle or the daemon predates it.
    private(set) var activeEntries: [String]?
    /// True total from status; `activeEntries` may be capped by the daemon.
    private(set) var activeCount: Int?
    /// The list to display: the live block's while running, else the saved one.
    var shownEntries: [String] { isRunning ? (activeEntries ?? entries) : entries }
    var shownCount: Int { isRunning ? (activeCount ?? shownEntries.count) : entries.count }
    var remaining: Double = 0
    var endsAt: Date?
    var warnings: [String] = []
    var emergencyReady: Double?
    /// Length of the running block in seconds. The daemon only reports what is left, so this is the duration chosen at start
    /// (+ any extension); a block already running when the app opens uses the first remaining value it sees.
    private(set) var blockTotal: Double = 0
    /// Shown inline when the helper is not installed or not answering.
    var daemonNote: String?
    var errorNote: String?
    /// A change request (start, extend, add, emergency) is in flight; `showSpinner` follows 300 ms later so quick calls never flash one.
    private(set) var pending = false
    private(set) var showSpinner = false
    private var inflight = 0

    /// Pushed screens above home; empty means the main screen.
    private(set) var stack: [Screen] = []
    private(set) var motion = Motion.fade
    private(set) var screenChanges = 0
    var screen: Screen { stack.last ?? (isRunning ? .running : .home) }

    func push(_ s: Screen) { change(.push) { self.stack.append(s) } }
    func back() { change(.back) { _ = self.stack.popLast() } }
    /// App-menu Emergency Exit: straight to that screen, back returns to the main one.
    func showEmergency() { change(.push) { self.stack = [.emergency] } }
    func goHome() { change(.back) { self.stack = [] } }

    private func change(_ m: Motion, _ apply: @escaping () -> Void) {
        motion = m
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(20))   // let views see the new motion before the screen changes
            apply(); screenChanges += 1
            try? await Task.sleep(for: .milliseconds(600))
            motion = .fade   // later automatic home/running swaps fade in place
        }
    }

    var minutes: Int { Duration.stops[Int(stopIndex)] }

    init(demo: Bool, running: Bool = true, poll: Bool = true) {
        isDemo = demo
        if demo {
            let d = DemoDaemon(running: running)
            transport = { d.handle($0) }
            store = nil
            listName = "Deep work"
            entries = d.entries; mode = .blocklist; options = Options()
            // demo-only: open straight into a screen (JISEI_DEMO_SCREEN=blocklist|add|extend|emergency) for screenshots
            switch ProcessInfo.processInfo.environment["JISEI_DEMO_SCREEN"] {
            case "blocklist": stack = [.blocklist]
            case "add": stack = [.blocklist, .add]
            case "extend": stack = [.extend]
            case "emergency": stack = [.emergency]
            default: break
            }
            // demo-only: preset the duration (minutes) to see the slider wash at a given value
            if let m = ProcessInfo.processInfo.environment["JISEI_DEMO_MINUTES"].flatMap(Int.init) {
                stopIndex = Double(Duration.index(ofMinutes: m))
            }
        } else {
            let c = JiseiClient()
            transport = { try c.send($0) }
            store = ProfileStore()
            listName = "Default"
            let p = try? store!.load("Default")
            entries = p?.entries ?? []; mode = p?.mode ?? .blocklist; options = p?.options ?? Options()
        }
        if poll { Task { await self.pollForever() } }
    }

    func setStack(_ s: [Screen]) { stack = s }

    /// Preview/render state, no transport.
    func setPreview(running: Bool, remaining: Double = 6130) {
        isRunning = running; self.remaining = remaining
        endsAt = running ? Date().addingTimeInterval(remaining) : nil
    }

    private func pollForever() async {
        while !Task.isCancelled {
            _ = await send(.status)
            try? await Task.sleep(for: .seconds(1))
        }
    }

    @discardableResult
    func send(_ req: Request) async -> Response? {
        let t = transport
        let tracked = req != .status
        if tracked { beginPending() }
        defer { if tracked { endPending() } }
        let result = await Task.detached { Result { try t(req) } }.value
        guard case .success(let r) = result else {
            daemonNote = "Jisei's helper is not answering. In Terminal, run: sudo jisei install"
            isRunning = false
            return nil
        }
        daemonNote = nil
        if !r.ok { errorNote = r.error } else if req != .status { errorNote = nil }
        let active = r.ok && r.state == "active"
        isRunning = active
        activeEntries = active ? r.entries : nil
        activeCount = active ? r.entryCount : nil
        remaining = active ? (r.remainingSeconds ?? 0) : 0
        endsAt = active ? Date().addingTimeInterval(remaining) : nil
        if !active { blockTotal = 0 } else if blockTotal == 0 { blockTotal = isDemo ? remaining / (ProcessInfo.processInfo.environment["JISEI_DEMO_LEFT"].flatMap(Double.init) ?? 0.65) : remaining }   // demo: ~35% already elapsed
        warnings = r.warnings
        emergencyReady = r.emergencyReadyInSeconds
        return r
    }

    private func beginPending() {
        inflight += 1; pending = true
        Task { try? await Task.sleep(for: .milliseconds(300)); if pending { showSpinner = true } }
    }
    private func endPending() {
        inflight -= 1
        if inflight == 0 { pending = false; showSpinner = false }
    }

    /// True when the daemon answered ok.
    func start() async -> Bool {
        let ok = await send(.startBlock(entries: entries, mode: mode, options: options, durationSeconds: minutes * 60))?.ok == true
        if ok && isRunning { blockTotal = Double(minutes * 60) }
        return ok
    }
    func extend(seconds: Int) async -> Bool {
        let ok = await send(.extendBlock(seconds: seconds))?.ok == true
        if ok && isRunning { blockTotal += Double(seconds) }
        return ok
    }

    /// Seconds an emergency exit must wait: set at block start, else the strictness default (locked 1 h, gentle 2 min).
    var emergencyDelay: Int { options.emergencyDelaySeconds ?? (options.strictness == .gentle ? 120 : 3600) }

    /// While a block runs the daemon also learns the new entries; the saved list always does.
    func add(_ new: [String]) {
        let fresh = insert(new)
        if isRunning && !fresh.isEmpty { Task { await send(.addEntries(fresh)) } }
    }
    /// Saves, then (while running) waits for the daemon; false only when the daemon refused or did not answer.
    func addNow(_ new: [String]) async -> Bool {
        let fresh = insert(new)
        return isRunning && !fresh.isEmpty ? await send(.addEntries(fresh))?.ok == true : true
    }
    private func insert(_ new: [String]) -> [String] {
        let fresh = new.filter { !entries.contains($0) }
        guard !fresh.isEmpty else { return [] }
        entries += fresh; save()
        return fresh
    }
    func remove(_ gone: Set<String>) { entries.removeAll { gone.contains($0) }; save() }
    func setMode(_ m: Mode) { mode = m; save() }
    private func save() { try? store?.save(listName, Profile(entries: entries, mode: mode, options: options)) }

    /// Count first: "12 sites · news.example, video.example…"
    var summary: String {
        let n = shownEntries.count
        let count = "\(n) site\(n == 1 ? "" : "s")"
        if mode == .allowlist { return "Allowing \(count) · everything else blocked" }
        if n == 0 { return "The blocklist is empty" }
        return "\(count) · " + shownEntries.prefix(2).joined(separator: ", ") + (n > 2 ? "…" : "")
    }
}
