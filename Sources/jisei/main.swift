import Foundation
import JiseiClient
import JiseiEngine
import JiseiShared

func die(_ m: String) -> Never { FileHandle.standardError.write(Data((m + "\n").utf8)); exit(1) }

let usage = """
usage:
  sudo jisei install | uninstall
  jisei status
  jisei start --duration <min> [--allowlist] [--allow-local] [--common-subdomains] [--no-encrypted-dns-block] [--block-vpn-sites] [--emergency-delay <min>] <entries-file|->
  jisei extend <min>
  jisei emergency request | confirm [phrase]
"""

func minutes(_ s: String?) -> Int {
    guard let s, let m = Double(s), m > 0, m <= 24 * 60 else { die("expected minutes between 0 and 1440\n" + usage) }
    return Int((m * 60).rounded())
}

func ask(_ r: Request) -> Response {
    do { return try JiseiClient().send(r) }
    catch { die("cannot reach the Jisei daemon (\(error)). Install it with: sudo jisei install") }
}

func fmt(_ s: Double) -> String { "\(Int(s) / 3600)h \(Int(s) % 3600 / 60)m \(Int(s) % 60)s" }

func report(_ r: Response) -> Never {
    if !r.ok { die("refused: \(r.error ?? "unknown error")") }
    if r.state == "active" {
        print("block active, \(fmt(r.remainingSeconds ?? 0)) left, \(r.mode?.rawValue ?? "?"), \(r.entryCount ?? 0) entries")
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
    guard let r = shell("/bin/launchctl", ["bootstrap", "system", Paths.plist]), r.exitCode == 0 else { die("launchctl bootstrap failed") }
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
    for p in [Paths.helper, Paths.plist, Paths.socket, Paths.logFile, Paths.stateDir] { try? FileManager.default.removeItem(atPath: p) }
    print("uninstalled")
    exit(0)
}

func readEntries(_ path: String) -> [String] {
    let data: Data
    if path == "-" { data = FileHandle.standardInput.readDataToEndOfFile() }
    else { guard let d = FileManager.default.contents(atPath: path) else { die("cannot read \(path)") }; data = d }
    guard let text = String(data: data, encoding: .utf8) else { die("entries file is not UTF-8") }
    return text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") }
}

func start(_ a: [String]) -> Never {
    var duration: Int?, delay: Int?, file: String?, mode = Mode.blocklist, local = false, subs = false, encDNS = true, vpnSites = false
    var i = 0
    while i < a.count {
        switch a[i] {
        case "--duration": i += 1; duration = minutes(i < a.count ? a[i] : nil)
        case "--emergency-delay": i += 1; delay = minutes(i < a.count ? a[i] : nil)
        case "--allowlist": mode = .allowlist
        case "--allow-local": local = true
        case "--common-subdomains": subs = true
        case "--no-encrypted-dns-block": encDNS = false
        case "--block-vpn-sites": vpnSites = true
        default:
            if a[i].hasPrefix("-") && a[i] != "-" { die("unknown option \(a[i])\n" + usage) }
            guard file == nil else { die("only one entries file\n" + usage) }
            file = a[i]
        }
        i += 1
    }
    guard let duration, let file else { die(usage) }
    report(ask(.startBlock(entries: readEntries(file), mode: mode,
                           options: Options(allowLocalNetworks: local, includeCommonSubdomains: subs, emergencyDelaySeconds: delay,
                                            blockEncryptedDNS: encDNS, blockVPNSites: vpnSites),
                           durationSeconds: duration)))
}

let args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case "install": install()
case "uninstall": uninstall()
case "status": report(ask(.status))
case "start": start(Array(args.dropFirst()))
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
