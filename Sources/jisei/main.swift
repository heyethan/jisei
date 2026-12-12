import Foundation
import JiseiClient
import JiseiEngine
import JiseiShared

func die(_ m: String) -> Never { FileHandle.standardError.write(Data((m + "\n").utf8)); exit(1) }

let usage = """
usage:
  sudo jisei install | uninstall
  jisei status
  jisei start (--duration <min> | --until <time>) [--yes] [flags] (<entries-file|-> | --profile <name>)
  jisei add <entries-file|->
  jisei extend <min>
  jisei profile save <name> [flags] <entries-file|-> | list | show <name> | delete <name>
  jisei schedule add <name> --days mon,tue,... --at <time> (--duration <min> | --until <time>) [flags] (<entries-file|-> | --profile <name>)
  jisei schedule list | remove <name>
flags: [--allowlist] [--allow-local] [--common-subdomains] [--no-encrypted-dns-block] [--block-vpn-sites] [--emergency-delay <min>] [--strictness locked|gentle]
times: 5pm, 5:30pm or 17:00 (local); shown as 12-hour
  jisei emergency request | confirm [phrase]
"""

func minutes(_ s: String?) -> Int {
    guard let s, let m = Double(s), m > 0, m <= 24 * 60 else { die("expected minutes between 0 and 1440\n" + usage) }
    return Int((m * 60).rounded())
}

func ask(_ r: Request) -> Response {
    do { return try JiseiClient().send(r) }
    catch let e as POSIXError where [.ENOENT, .ECONNREFUSED].contains(e.code) {
        die("cannot reach the Jisei daemon (\(e)). Install it with: sudo jisei install")
    } catch let e as Frame.Err where e == .io || e == .closed {
        die("the Jisei daemon did not answer in time; it may still be working: check `jisei status`")
    } catch { die("cannot talk to the Jisei daemon (\(error))") }
}

func fmt(_ s: Double) -> String { "\(Int(s) / 3600)h \(Int(s) % 3600 / 60)m \(Int(s) % 60)s" }

func report(_ r: Response) -> Never {
    if !r.ok { die("refused: \(r.error ?? "unknown error")") }
    if r.state == "active" {
        print("block active, \(fmt(r.remainingSeconds ?? 0)) left, ends \(r.endsAt.map { fmtEnd($0) } ?? "?"), \(r.mode?.rawValue ?? "?"), \(r.entryCount ?? 0) entries, \(r.strictness?.rawValue ?? "locked")")
        for w in r.warnings { print("warning: \(w)") }
        if let e = r.emergencyReadyInSeconds {
            print(e == 0 ? "emergency exit: ready, run `jisei emergency confirm`" : "emergency exit: requested, can be confirmed in \(fmt(e))")
        }
    } else { print("no block active") }
    exit(0)
}

func shell(_ path: String, _ args: [String]) -> ProcessResult? { try? SystemProcessRunner().run(path, args, timeout: 30) }

func requireRoot() { guard geteuid() == 0 else { die("run with sudo") } }

func chownRoot(_ path: String, _ mode: Int) throws {
    try FileManager.default.setAttributes([.posixPermissions: mode, .ownerAccountID: 0, .groupOwnerAccountID: 0], ofItemAtPath: path)
}

/// true only when the daemon answers and says a block is running
func blockActive() -> Bool? {
    guard let r = try? JiseiClient().send(.status) else { return nil }
    return r.state == "active"
}

func install() {
    requireRoot()
    if blockActive() == true { die("a block is active; not touching the daemon") }
    guard let me = Bundle.main.executableURL else { die("cannot find myself") }
    let src = me.deletingLastPathComponent().appendingPathComponent("jiseid").resolvingSymlinksInPath().path
    guard FileManager.default.isExecutableFile(atPath: src) else { die("jiseid not found next to jisei (\(src)); run `swift build -c release` first") }
    let fm = FileManager.default
    do {
        _ = shell("/bin/launchctl", ["bootout", "system/\(Paths.label)"])   // fine if not loaded
        try fm.createDirectory(atPath: (Paths.helper as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try? fm.removeItem(atPath: Paths.helper)
        try fm.copyItem(atPath: src, toPath: Paths.helper)
        try chownRoot(Paths.helper, 0o755)
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
          <key>Label</key><string>\(Paths.label)</string>
          <key>ProgramArguments</key><array><string>\(Paths.helper)</string></array>
          <key>RunAtLoad</key><true/>
          <key>KeepAlive</key><true/>
          <key>StandardErrorPath</key><string>\(Paths.logFile)</string>
        </dict></plist>

        """
        try plist.write(toFile: Paths.plist, atomically: true, encoding: .utf8)
        try chownRoot(Paths.plist, 0o644)
    } catch { die("install failed: \(error)") }
    // bootout returns before launchd has finished removing the old job; bootstrapping too early fails (EIO).
    for _ in 0..<40 where shell("/bin/launchctl", ["print", "system/\(Paths.label)"])?.exitCode == 0 { Thread.sleep(forTimeInterval: 0.25) }
    var boot = shell("/bin/launchctl", ["bootstrap", "system", Paths.plist])
    for _ in 0..<4 where boot?.exitCode != 0 { Thread.sleep(forTimeInterval: 1); boot = shell("/bin/launchctl", ["bootstrap", "system", Paths.plist]) }
    guard let r = boot, r.exitCode == 0 else { die("launchctl bootstrap failed: \(boot?.stderr ?? "no output")") }
    for _ in 0..<20 { if blockActive() != nil { print("installed; daemon is running"); exit(0) }; Thread.sleep(forTimeInterval: 0.25) }
    die("installed, but the daemon did not answer; see \(Paths.logFile)")
}

func uninstall() {
    requireRoot()
    let stateDir = URL(fileURLWithPath: Paths.stateDir)
    let store = StateStore(paths: [stateDir.appendingPathComponent("state-a.json"), stateDir.appendingPathComponent("state-b.json")])
    switch blockActive() {
    case true?: die("a block is active; uninstall is refused until it ends (#49)")
    case false?: break
    case nil:   // daemon not answering: the state files decide
        switch try? TimerKeeper(clock: SystemClock(), store: store).status() {
        case .none?, .expired?: break
        default: die("daemon is not answering and a block may still be active; not uninstalling")
        }
    }
    _ = shell("/bin/launchctl", ["bootout", "system/\(Paths.label)"])
    // rules first: the pf token lives in the state dir
    do { try PFController(anchor: Paths.anchor, runner: SystemProcessRunner(), tokenFile: stateDir.appendingPathComponent("pf-token")).clear() }
    catch { print("warning: pf clear failed: \(error)") }
    do { try HostsController(path: URL(fileURLWithPath: Paths.hosts)).remove() } catch { print("warning: hosts cleanup failed: \(error)") }
    _ = shell("/usr/bin/killall", ["-HUP", "mDNSResponder"])   // pf may have blocked the system resolver; best effort
    for p in [Paths.helper, Paths.plist, Paths.socket, Paths.logFile, Paths.stateDir] { try? FileManager.default.removeItem(atPath: p) }
    print("uninstalled")
    exit(0)
}

func readText(_ path: String) -> String {
    let data: Data
    if path == "-" { data = FileHandle.standardInput.readDataToEndOfFile() }
    else { guard let d = FileManager.default.contents(atPath: path) else { die("cannot read \(path)") }; data = d }
    guard let text = String(data: data, encoding: .utf8) else { die("entries file is not UTF-8") }
    return text
}

/// Reads, dedupes and validates a list, prints the report, and refuses when nothing is valid (#23).
func readEntries(_ path: String) -> [String] {
    let r = EntryReport(text: readText(path))
    print(r.summary)
    if let t = r.truncatedReason { die("refused: \(t); nothing sent") }
    if r.accepted.isEmpty { die("no valid entries; nothing sent") }
    return r.accepted
}

func tryOrDie<T>(_ f: () throws -> T) -> T {
    do { return try f() } catch let e as CLIError { die(e.message + "\n" + usage) } catch { die("\(error)") }
}

let profiles = ProfileStore()

/// Entries, mode and options from `--profile` or a file argument, with flags applied on top.
func resolveProfile(_ f: Flags, file: String?) -> Profile {
    var p: Profile
    if let name = f.profile {
        guard file == nil else { die("use either --profile or an entries file, not both") }
        p = tryOrDie { try profiles.load(name) }
    } else {
        guard let file else { die("need an entries file or --profile\n" + usage) }
        p = Profile(entries: readEntries(file), mode: .blocklist, options: Options())
    }
    return f.apply(to: p)
}

/// --duration, or --until (next occurrence of that time)
func blockSeconds(_ f: Flags) -> Int {
    switch (f.duration, f.until) {
    case (let d?, nil): return d
    case (nil, let u?): return tryOrDie { try secondsUntil(u, now: Date()) }
    default: die("give exactly one of --duration or --until\n" + usage)
    }
}

func start(_ a: [String]) -> Never {
    let f = tryOrDie { try Flags(a) }
    guard f.positionals.count <= 1 else { die("only one entries file\n" + usage) }
    let p = resolveProfile(f, file: f.positionals.first)
    let secs = blockSeconds(f)
    if !f.yes {
        guard isatty(0) == 1 else { die("refusing to start without confirmation: stdin is not a terminal. Pass --yes to start anyway") }
        let r = ask(.previewBlock(entries: p.entries, mode: p.mode, options: p.options, durationSeconds: secs))
        guard r.ok else { die("refused: \(r.error ?? "unknown error")") }
        print("""
        This block will end \(r.endsAt.map { fmtEnd($0) } ?? "?"), in \(fmt(r.remainingSeconds ?? 0)). It cannot be shortened.
          mode: \(r.mode?.rawValue ?? "?"), strictness: \(r.strictness?.rawValue ?? "locked")
          \(r.entryCount ?? 0) entries, \(r.pfRuleCount ?? 0) pf rules, \(r.hostsLineCount ?? 0) hosts lines
        """)
        for w in r.warnings { print("  warning: \(w)") }
        print("Start? [y/N] ", terminator: "")
        guard let yes = readLine(), ["y", "yes"].contains(yes.lowercased()) else { print("not started"); exit(0) }
    }
    report(ask(.startBlock(entries: p.entries, mode: p.mode, options: p.options, durationSeconds: secs)))
}

func profileCommand(_ a: [String]) -> Never {
    switch (a.first, a.count) {
    case ("save", _):
        let f = tryOrDie { try Flags(Array(a.dropFirst())) }
        guard f.positionals.count == 2, f.profile == nil else { die(usage) }
        guard isValidName(f.positionals[0]) else { die("profile name: 1-64 letters, digits, space, _ or -") }
        let p = resolveProfile(f, file: f.positionals[1])
        tryOrDie { try profiles.save(f.positionals[0], p) }
        print("profile \(f.positionals[0]) saved")
    case ("list", 1): profiles.list().forEach { print($0) }
    case ("show", 2):
        let p = tryOrDie { try profiles.load(a[1]) }
        print("mode: \(p.mode.rawValue), strictness: \(p.options.strictness.rawValue), \(p.entries.count) entries")
        p.entries.forEach { print("  \($0)") }
    case ("delete", 2):
        tryOrDie { try profiles.delete(a[1]) }
        print("profile \(a[1]) deleted")
    default: die(usage)
    }
    exit(0)
}

func scheduleCommand(_ a: [String]) -> Never {
    switch a.first {
    case "add":
        let f = tryOrDie { try Flags(Array(a.dropFirst())) }
        guard let name = f.positionals.first, f.positionals.count <= 2, let days = f.days, let at = f.at else { die(usage) }
        guard let c = parseClock(at) else { die("cannot read time \"\(at)\"\n" + usage) }
        let secs: Int
        switch (f.duration, f.until) {
        case (let d?, nil): secs = d
        case (nil, let u?):
            guard let e = parseClock(u) else { die("cannot read time \"\(u)\"\n" + usage) }
            secs = ((e.hour * 60 + e.minute - c.hour * 60 - c.minute + 1440) % 1440) * 60
            if secs == 0 { die("--until equals --at") }
        default: die("give exactly one of --duration or --until\n" + usage)
        }
        let p = resolveProfile(f, file: f.positionals.count == 2 ? f.positionals[1] : nil)
        let start = String(format: "%02d:%02d", c.hour, c.minute)
        let r = ask(.addSchedule(Schedule(name: name, weekdays: tryOrDie { try parseDays(days) }, start: start, durationSeconds: secs,
                                          entries: p.entries, mode: p.mode, options: p.options)))
        guard r.ok else { die("refused: \(r.error ?? "unknown error")") }
        print("schedule \(name) saved")
        exit(0)
    case "list":
        let r = ask(.listSchedules)
        guard r.ok else { die("refused: \(r.error ?? "unknown error")") }
        if r.schedules.isEmpty { print("no schedules") }
        for s in r.schedules {
            let p = s.start.split(separator: ":").compactMap { Int($0) }
            let total = (p.first ?? 0) * 60 + (p.last ?? 0) + s.durationSeconds / 60
            let end = fmt12(hour: total / 60 % 24, minute: total % 60)
            print("\(s.name): \(s.weekdays.map(dayName).joined(separator: " ")) \(fmt12(hhmm: s.start)) to \(end) (\(fmt(Double(s.durationSeconds)))), \(s.mode.rawValue), \(s.entries.count) entries, \(s.options.strictness.rawValue)")
        }
        exit(0)
    case "remove":
        guard a.count == 2 else { die(usage) }
        let r = ask(.removeSchedule(name: a[1]))
        guard r.ok else { die("refused: \(r.error ?? "unknown error")") }
        print("schedule \(a[1]) removed")
        exit(0)
    default: die(usage)
    }
}

let args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case "install": install()
case "uninstall": uninstall()
case "status": report(ask(.status))
case "start": start(Array(args.dropFirst()))
case "add": guard args.count == 2 else { die(usage) }; report(ask(.addEntries(readEntries(args[1]))))
case "profile": profileCommand(Array(args.dropFirst()))
case "schedule": scheduleCommand(Array(args.dropFirst()))
case "extend": report(ask(.extendBlock(seconds: minutes(args.count == 2 ? args[1] : nil))))
case "emergency":
    switch args.count > 1 ? args[1] : "" {
    case "request": report(ask(.requestEmergencyExit))
    case "confirm":
        var phrase = args.count > 2 ? args[2] : ""
        if args.count <= 2 {
            print("Type this phrase exactly to end the block early:\n  \(Constants.emergencyPhrase)\n> ", terminator: "")
            phrase = readLine() ?? ""
        }
        report(ask(.confirmEmergencyExit(phrase: phrase)))
    default: die(usage)
    }
default: die(usage)
}
