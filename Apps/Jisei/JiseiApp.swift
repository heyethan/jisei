import SwiftUI

@main
struct JiseiApp: App {
    @State private var model: AppModel
    @Environment(\.openWindow) private var openWindow

    init() {
        let env = ProcessInfo.processInfo.environment
        if let dir = env["JISEI_RENDER_DIR"] { RenderCheck.run(into: dir); exit(0) }
        if CommandLine.arguments.contains("--agent") { MainActor.assumeIsolated { Agent.run() } }   // headless, never returns
        MainActor.assumeIsolated { Agent.installIfNeeded() }
        DispatchQueue.main.async { IconStyle.applySaved() }   // after NSApp exists
        _model = State(initialValue: AppModel(demo: env["JISEI_DEMO"] == "1", running: env["JISEI_DEMO_STATE"] != "idle"))
    }

    var body: some Scene {
        Window("Jisei", id: "main") { RootView().environment(model) }
            .windowResizability(.contentSize)
            .windowStyle(.hiddenTitleBar)
            .commands {
                CommandGroup(after: .appInfo) {
                    Button("Emergency Exit…") { model.showEmergency(); openWindow(id: "main"); NSApp.activate(ignoringOtherApps: true) }.disabled(!model.isRunning)
                }
            }
        // Only while a block runs: the Jisei mark; click opens the panel below.
        MenuBarExtra(isInserted: Binding(get: { model.isRunning }, set: { _ in })) {
            MenuBarPanel().environment(model)
        } label: {
            Image(nsImage: Self.mark)   // mark only (Ethan 2026-12-10); the countdown lives in the panel
        }
        .menuBarExtraStyle(.window)
        Settings { SettingsView() }   // ⌘, : Dock icon style
    }

    /// The brand symbol as a template image, so the menu bar tints it for light/dark and the selected state.
    static let mark: NSImage = {
        let img = Bundle.main.url(forResource: "MenuBarSymbol", withExtension: "svg").flatMap(NSImage.init(contentsOf:))
            ?? NSImage(systemSymbolName: Glyph.timer, accessibilityDescription: nil)!
        img.size = NSSize(width: 15, height: 16.6)   // symbol viewBox is 76 x 84
        img.isTemplate = true
        img.accessibilityDescription = "Jisei"
        return img
    }()
}

/// Menu-bar dropdown: countdown, end time, progress, then the sites. Same springs and staggered reveal as the window.
struct MenuBarPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Bumped each time the panel's window opens; used as the content's identity so every open rebuilds the views
    /// and the staggered spring reveal plays again (SwiftUI keeps menu-bar-extra content alive between opens).
    @State private var opens = 0
    @State private var window: NSWindow?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(Duration.clock(model.remaining))
                .font(.system(size: 40, weight: .thin).monospacedDigit())
                .contentTransition(.numericText(countsDown: true))
                .animation(reduceMotion ? nil : M.roll, value: Int(model.remaining.rounded(.up)))
                .reveal(0, x: -12)
            if let end = model.endsAt { Text("ends \(endsText(end))").foregroundStyle(Color.quiet).reveal(0.06, x: -12) }
            BlockProgress(total: model.blockTotal, remaining: model.remaining).frame(height: 3).reveal(0.1)
            Text(model.mode == .allowlist ? "Only these are allowed" : "\(model.shownCount.formatted()) site\(model.shownCount == 1 ? "" : "s") blocked")
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 4).reveal(0.12, x: -12)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(model.shownEntries.enumerated()), id: \.element) { i, e in
                        HStack(spacing: 10) {
                            MonogramFace(text: monogram(e), symbol: monogramSymbol(e)).font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
                                .frame(width: 20, height: 20).background(Circle().fill(Color.monogram)).accessibilityHidden(true)
                            Text(e).lineLimit(1).truncationMode(.middle)
                        }
                        .reveal(0.14 + 0.03 * Double(min(i, 8)), x: -8)   // ponytail: stagger capped at 9 rows
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 200).fixedSize(horizontal: false, vertical: true)
            // more rows than fit: fade the bottom edge so the cut row reads as "scroll for more", not clipped
            .mask(LinearGradient(stops: [.init(color: .black, location: 0),
                                         .init(color: .black, location: model.shownEntries.count > 7 ? 0.8 : 1),
                                         .init(color: .black.opacity(model.shownEntries.count > 7 ? 0 : 1), location: 1)],
                                 startPoint: .top, endPoint: .bottom))
            Button("Open Jisei") { openWindow(id: "main"); NSApp.activate(ignoringOtherApps: true) }
                .secondaryButton().frame(maxWidth: .infinity, alignment: .trailing).reveal(0.2, x: 12)
        }
        .padding(16).frame(width: 280)
        .id(opens)
        .background(WindowReader(window: $window))
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { n in
            if let w = n.object as? NSWindow, w === window { opens += 1 }
        }
    }
}

/// Hands back the NSWindow hosting a view.
private struct WindowReader: NSViewRepresentable {
    @Binding var window: NSWindow?
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ v: NSView, context: Context) {
        DispatchQueue.main.async { if window !== v.window { window = v.window } }
    }
}
