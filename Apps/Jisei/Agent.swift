import AppKit
import UserNotifications
import JiseiShared

/// `Jisei --agent`: the same bundle, headless, run by a LaunchAgent. Polls the daemon through AppModel and posts
/// "Block started" / "Block ended" notifications on transitions only. The normal UI never posts.
@MainActor
enum Agent {
    static let label = "com.ethankd.jisei.agent"

    /// Never returns: an accessory-less NSApplication run loop with no windows, menu-bar item or Dock icon.
    static func run() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        let model = AppModel(demo: false, poll: false)
        Task {
            var was: Bool?   // nil until the first answer: the state seen at launch posts nothing
            while true {
                if let r = await model.send(.status) {
                    let now = r.ok && r.state == "active"
                    if let w = was, w != now { post(center, r, started: now) }
                    was = now
                }   // no answer (daemon down) = no change, so a hiccup never fakes an end
                try? await Task.sleep(for: .seconds(2))
            }
        }
        app.run()
        exit(0)
    }

    private static func post(_ center: UNUserNotificationCenter, _ r: Response, started: Bool) {
        let c = UNMutableNotificationContent()
        if started {
            let n = r.entryCount ?? 0
            let count = r.mode == .allowlist ? "\(n) allowed" : "\(n) sites"
            let ends = r.endsAt.map { "Ends \(endsText(Date(timeIntervalSince1970: $0))) · " } ?? ""
            c.title = "Block started"; c.body = ends + count
        } else {
            c.title = "Block ended"; c.body = "Your sites are open again."
        }
        c.sound = .default
        center.add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    // MARK: LaunchAgent install (UI instance, idempotent)

    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static func plistData(executable: String) -> Data? {
        let d: [String: Any] = ["Label": label, "ProgramArguments": [executable, "--agent"],
                                "RunAtLoad": true, "KeepAlive": ["SuccessfulExit": false]]
        return try? PropertyListSerialization.data(fromPropertyList: d, format: .xml, options: 0)
    }

    /// Writes the plist and bootstraps it; if one exists for another executable path, rewrites it and re-bootstraps.
    static func installIfNeeded() {
        let env = ProcessInfo.processInfo.environment
        guard env["JISEI_DEMO"] != "1", env["JISEI_RENDER_DIR"] == nil,
              let exe = Bundle.main.executablePath, let data = plistData(executable: exe) else { return }
        let url = plistURL
        let old = (try? Data(contentsOf: url)).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
        let same = (old?["ProgramArguments"] as? [String])?.first == exe
        if same { return }   // ponytail: assumes a matching plist is already loaded; it is re-bootstrapped at every login anyway
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? data.write(to: url, options: .atomic)) != nil else { return }
        let domain = "gui/\(getuid())"
        if old != nil { launchctl(["bootout", "\(domain)/\(label)"]) }
        launchctl(["bootstrap", domain, url.path])   // already-loaded errors are ignored
    }

    private static func launchctl(_ args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try? p.run(); p.waitUntilExit()
    }
}
