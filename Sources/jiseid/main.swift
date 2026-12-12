import Foundation
import JiseiDaemonCore
import JiseiEngine
import JiseiShared

func log(_ m: String) {
    FileHandle.standardError.write(Data("\(ISO8601DateFormatter().string(from: Date())) jiseid: \(m)\n".utf8))
}

#if !DEBUG
guard geteuid() == 0 else { log("must run as root"); exit(1) }
#endif

// A client that vanishes before the reply must not kill the daemon.
signal(SIGPIPE, SIG_IGN)

let stateDir = URL(fileURLWithPath: Paths.stateDir)
do {
    try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stateDir.path)
} catch { log("cannot create state dir: \(error)"); exit(1) }

let daemon = Daemon(
    clock: SystemClock(),
    store: StateStore(paths: [stateDir.appendingPathComponent("state-a.json"), stateDir.appendingPathComponent("state-b.json")]),
    pf: PFController(anchor: Paths.anchor, runner: SystemProcessRunner(), tokenFile: stateDir.appendingPathComponent("pf-token")),
    hosts: HostsController(path: URL(fileURLWithPath: Paths.hosts)),
    resolver: SystemResolver(),
    bypassCheck: NetworkBypassDetector(runner: SystemProcessRunner()).warnings,
    systemDNS: { SystemDNS.encryptedServers() },
    log: log)
daemon.start()

let server = SocketServer(path: Paths.socket, log: log) { daemon.handle($0) }
do { try server.start() } catch { log("cannot listen on \(Paths.socket): \(error)"); exit(1) }

let queue = DispatchQueue(label: "jisei.tick")
let ticker = DispatchSource.makeTimerSource(queue: queue)
ticker.schedule(deadline: .now() + 1, repeating: 1)
ticker.setEventHandler { daemon.tick() }
ticker.resume()

// SIGTERM / SIGINT: leave. An active block stays in force; the next start re-applies it.
var sources: [DispatchSourceSignal] = []
for sig in [SIGTERM, SIGINT] {
    signal(sig, SIG_IGN)
    let s = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    s.setEventHandler { log("signal \(sig): exiting, any active block stays in force"); server.stop(); exit(0) }
    s.resume()
    sources.append(s)
}
log("started")
dispatchMain()
