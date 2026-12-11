import SwiftUI

/// JISEI_RENDER_DIR=<dir>: writes layout PNGs of each screen in demo state from an offscreen NSHostingView, then exits
/// before any window opens. Offscreen drawing cannot show live Liquid Glass or materials, so these are layout checks only.
@MainActor
enum RenderCheck {
    static func run(into dir: String) {
        _ = NSApplication.shared
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        for (dark, name) in [(false, "light"), (true, "dark")] {
            let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
            let idle = AppModel(demo: true, running: false, poll: false); idle.setPreview(running: false)
            let busy = AppModel(demo: true, poll: false); busy.setPreview(running: true)
            func save<V: View>(_ v: V, _ file: String, width: CGFloat) {
                let host = NSHostingView(rootView: v.background(Color(nsColor: .windowBackgroundColor)))
                host.appearance = appearance
                host.frame = NSRect(x: 0, y: 0, width: width, height: 10)
                host.layoutSubtreeIfNeeded()
                host.frame.size = host.fittingSize
                host.layoutSubtreeIfNeeded()
                // never ordered front: an unshown window still gives AppKit controls a backing store
                let win = NSWindow(contentRect: host.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
                win.appearance = appearance
                win.contentView = host
                host.layoutSubtreeIfNeeded()
                RunLoop.current.run(until: Date().addingTimeInterval(0.4))
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/\(file)-\(name).png"))
            }
            // each screen at its own window size; sizes mirror height(_:) in Views.swift
            func screen(_ m: AppModel, _ stack: [Screen], _ file: String) {
                m.setStack(stack)
                save(RootView().environment(m), file, width: 400)
            }
            screen(idle, [], "home"); screen(busy, [], "running")
            screen(idle, [.blocklist], "blocklist"); screen(busy, [.blocklist], "blocklist-running")
            screen(idle, [.blocklist, .add], "add"); screen(busy, [.extend], "extend"); screen(busy, [.emergency], "emergency")
            save(MenuBarPanel().environment(busy), "menubar-panel", width: 280)
            save(SettingsView(), "settings", width: 480)
        }
    }
}
