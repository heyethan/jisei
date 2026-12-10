import SwiftUI

@main
struct JiseiApp: App {
    @State private var model: AppModel
    @Environment(\.openWindow) private var openWindow

    init() {
        let env = ProcessInfo.processInfo.environment
        if let dir = env["JISEI_RENDER_DIR"] { RenderCheck.run(into: dir); exit(0) }
        _model = State(initialValue: AppModel(demo: env["JISEI_DEMO"] == "1", running: env["JISEI_DEMO_STATE"] != "idle"))
    }

    var body: some Scene {
        Window("Jisei", id: "main") { RootView().environment(model) }
            .windowResizability(.contentSize)
            .windowStyle(.hiddenTitleBar)
            .commands {
                CommandGroup(after: .appInfo) {
                    Button("Emergency Exit…") { openWindow(id: "emergency") }.disabled(!model.isRunning)
                }
            }
        Window("Blocklist", id: "blocklist") { BlocklistView().environment(model) }
            .defaultSize(width: 420, height: 460)
        Window("Emergency Exit", id: "emergency") { EmergencyView().environment(model) }
            .windowResizability(.contentSize)
        MenuBarExtra(isInserted: Binding(get: { model.isRunning }, set: { _ in })) {
            Button("Open Jisei") { openWindow(id: "main"); NSApp.activate(ignoringOtherApps: true) }
        } label: {
            Label(Duration.clock(model.remaining), systemImage: Glyph.timer)
        }
    }
}
