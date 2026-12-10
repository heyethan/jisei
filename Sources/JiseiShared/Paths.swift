import Foundation

/// Fixed install locations. Environment overrides exist ONLY in DEBUG builds (manual dev runs).
public enum Paths {
    public static let label = "com.ethankd.jisei.daemon"
    public static let helper = "/Library/PrivilegedHelperTools/com.ethankd.jisei.daemon"
    public static let plist = "/Library/LaunchDaemons/com.ethankd.jisei.daemon.plist"
    public static let logFile = "/var/log/jisei-daemon.log"

    static func value(_ key: String, _ fallback: String) -> String {
        #if DEBUG
        if let v = ProcessInfo.processInfo.environment[key], !v.isEmpty { return v }
        #endif
        return fallback
    }
    public static var stateDir: String { value("JISEI_STATE_DIR", "/Library/Application Support/Jisei") }
    public static var socket: String { value("JISEI_SOCKET", "/var/run/jisei.sock") }
    public static var hosts: String { value("JISEI_HOSTS", "/etc/hosts") }
    public static var anchor: String { value("JISEI_ANCHOR", "com.apple/jisei") }
}
