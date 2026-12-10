import SwiftUI
import UniformTypeIdentifiers
import JiseiClient
import JiseiShared

// Standard controls adopt Liquid Glass on macOS 26 by themselves; these two pick the glass button styles there.
extension View {
    @ViewBuilder func primaryButton() -> some View {
        if #available(macOS 26, *) { buttonStyle(.glassProminent) } else { buttonStyle(.borderedProminent) }
    }
    @ViewBuilder func secondaryButton() -> some View {
        if #available(macOS 26, *) { buttonStyle(.glass) } else { buttonStyle(.bordered) }
    }
}

private let margin: CGFloat = 24

/// Glass controls blend inside one container on macOS 26; older systems get the plain content.
struct GlassGroup<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        // spacing 0: neighbouring buttons (12 pt apart) must not fuse into one blob; only glassEffectID morphs blend.
        if #available(macOS 26, *) { GlassEffectContainer(spacing: 0) { content } } else { content }
    }
}

extension View {
    /// Lets the Start Block glass morph into the timer controls (macOS 26).
    @ViewBuilder func morph(_ id: String, _ ns: Namespace.ID) -> some View {
        if #available(macOS 26, *) { glassEffectID(id, in: ns) } else { self }
    }
}

/// Window height per screen; the window is content-sized, so changing it resizes the window.
/// nil = fit the content (add/extend/emergency: fixed heights left empty bands; emergency also grows per step).
private func height(_ s: Screen) -> CGFloat? {
    switch s {
    case .home, .running: 320
    case .blocklist: 460
    case .add, .extend, .emergency: nil
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var ns

    private var transition: AnyTransition {
        if reduceMotion { return .opacity }
        switch model.motion {
        case .fade: return .opacity.combined(with: .scale(scale: 0.97))
        case .push: return .asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .move(edge: .leading).combined(with: .opacity))
        case .back: return .asymmetric(insertion: .move(edge: .leading).combined(with: .opacity), removal: .move(edge: .trailing).combined(with: .opacity))
        }
    }

    var body: some View {
        let screen = model.screen
        ZStack {
            GlassGroup {
                switch screen {
                case .home: MainView(ns: ns)
                case .running: TimerView(ns: ns)
                case .blocklist: BlocklistView()
                case .add: AddView { model.add($0) }
                case .extend: ExtendView()
                case .emergency: EmergencyView()
                }
            }
            .id(screen)
            .transition(transition)
        }
        .frame(width: 400, height: height(screen))
        .fixedSize(horizontal: false, vertical: height(screen) == nil)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .smooth, value: screen)
        // the block ended under an extend screen: nothing left to extend
        .onChange(of: model.isRunning) { if !model.isRunning && model.stack.last == .extend { model.goHome() } }
        // whole window is Liquid Glass (macOS 26) or a behind-window blur; title bar blends in via .hiddenTitleBar on the scene
        .background(GlassWindow().ignoresSafeArea())
    }
}

/// Whole-window glass: NSGlassEffectView on macOS 26, behind-window blur before; clears the window's own opaque fill.
struct GlassWindow: NSViewRepresentable {
    static let radius: CGFloat = 26

    func makeNSView(context: Context) -> NSView {
        if #available(macOS 26, *) {
            let v = NSGlassEffectView()
            v.style = .regular; v.cornerRadius = Self.radius
            return v
        }
        let v = NSVisualEffectView()
        v.material = .hudWindow; v.blendingMode = .behindWindow; v.state = .active
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {
        DispatchQueue.main.async {
            guard let w = v.window else { return }
            w.isOpaque = false; w.backgroundColor = .clear; w.titlebarAppearsTransparent = true
        }
    }
}

/// Grouped content sits on a glass panel, concentric with the window (window radius minus padding).
extension View {
    @ViewBuilder func panel() -> some View {
        let r = GlassWindow.radius - margin + 16   // 18
        if #available(macOS 26, *) { glassEffect(.regular, in: .rect(cornerRadius: r)) }
        else { background(.thinMaterial, in: RoundedRectangle(cornerRadius: r)) }
    }
}

/// Chrome of every pushed screen: glass back chevron (Esc), title, then the content.
struct SubScreen<Content: View>: View {
    @Environment(AppModel.self) private var model
    let title: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Button { model.back() } label: { Image(systemName: "chevron.left").frame(width: 14, height: 14) }
                    .secondaryButton().buttonBorderShape(.circle).controlSize(.large)
                    .keyboardShortcut(.cancelAction).accessibilityLabel("Back")
                Text(title).font(.headline)
                Spacer()
            }
            content
        }
        // extra top room keeps the back button clear of the traffic lights
        .padding(.top, 36).padding([.horizontal, .bottom], margin)
    }
}

struct Footer: View {
    @Environment(AppModel.self) private var model
    let buttonTitle: String
    let action: () -> Void
    var body: some View {
        HStack {
            Text(model.summary).foregroundStyle(.secondary).lineLimit(2).truncationMode(.tail).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            Button(buttonTitle, action: action).secondaryButton().controlSize(.large)
        }
    }
}

struct Notes: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        if let n = model.daemonNote { Text(n).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
        else if let e = model.errorNote { Text(e).font(.callout).foregroundStyle(.secondary) }
    }
}

struct MainView: View {
    let ns: Namespace.ID
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 32) {   // idle has less content than running in the same-size window: more air, not empty bands
            Button { model.start() } label: { Text("Start Block").frame(minWidth: 120) }
                .primaryButton().controlSize(.extraLarge).morph("primary", ns)
                .disabled(model.entries.isEmpty)
            VStack(spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(Duration.label(minutes: model.minutes)).font(.title3)
                    TimelineView(.everyMinute) { ctx in
                        Text("ends \(fmt12(ctx.date.addingTimeInterval(Double(model.minutes * 60))))").foregroundStyle(.secondary)
                    }
                }
                // no `step:` (macOS draws a tick per step); snap to whole stops in the binding instead
                Slider(value: Binding(get: { model.stopIndex }, set: { model.stopIndex = $0.rounded() }),
                       in: 0...Double(Duration.stops.count - 1)).accessibilityLabel("Block duration")
            }
            Notes()
            Footer(buttonTitle: "Edit Blocklist") { model.push(.blocklist) }
        }
        .padding(margin)
    }
}

struct TimerView: View {
    let ns: Namespace.ID
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: Glyph.timer).font(.title).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(Duration.clock(model.remaining))
                .font(.system(size: 72, weight: .thin).monospacedDigit())
                .contentTransition(.numericText(countsDown: true))
                .animation(reduceMotion ? nil : .snappy, value: Int(model.remaining.rounded(.up)))
                .accessibilityLabel("Time left \(Duration.label(minutes: max(1, Int(model.remaining / 60))))")
            HStack(spacing: 12) {
                Button("Add to Blocklist") { model.push(.add) }.morph("add", ns)
                Button("Extend Block Timer") { model.push(.extend) }.morph("extend", ns)
            }
            .secondaryButton().controlSize(.large)
            if !model.warnings.isEmpty { Text(model.warnings.joined(separator: " ")).font(.callout).foregroundStyle(.secondary) }
            Notes()
            Footer(buttonTitle: "View Blocklist") { model.push(.blocklist) }
        }
        .padding(margin)
    }
}

struct AddView: View {
    @Environment(AppModel.self) private var model
    @State private var text = ""
    let onAdd: ([String]) -> Void

    var body: some View {
        let report = EntryReport(text: text)
        SubScreen(title: "Add to Blocklist") {
            Text("One domain per line.").foregroundStyle(.secondary)
            TextEditor(text: $text).font(.body.monospaced()).scrollContentBackground(.hidden)
                .frame(height: 110).padding(8).panel()
            if !report.rejected.isEmpty {   // only takes space when there is something to say
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(report.rejected.prefix(3).enumerated()), id: \.offset) { _, r in
                        Label("\(r.text.prefix(40)): \(r.reason)", systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button("Add") { onAdd(report.accepted); model.back() }
                    .keyboardShortcut(.defaultAction).primaryButton().controlSize(.large)
                    .disabled(report.accepted.isEmpty || !report.rejected.isEmpty)
            }
            .animation(.smooth, value: report.rejected.count)
        }
    }
}

struct ExtendView: View {
    @Environment(AppModel.self) private var model
    @State private var index = Double(Duration.index(ofMinutes: 30))

    private var minutes: Int { Duration.stops[Int(index)] }

    var body: some View {
        SubScreen(title: "Extend Block Timer") {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 8) {
                    ForEach([15, 30, 60, 120], id: \.self) { m in
                        Button(Duration.label(minutes: m)) { index = Double(Duration.index(ofMinutes: m)) }.secondaryButton()
                    }
                }
                HStack(alignment: .firstTextBaseline) {
                    Text("Add \(Duration.label(minutes: minutes))").font(.title3)
                    Spacer()
                    Text("new end \(fmt12((model.endsAt ?? Date()).addingTimeInterval(Double(minutes * 60))))").foregroundStyle(.secondary)
                }
                Slider(value: Binding(get: { index }, set: { index = $0.rounded() }),
                       in: 0...Double(Duration.stops.count - 1)).accessibilityLabel("Extension")
            }
            .padding(16).panel()
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button("Extend") { model.extend(seconds: minutes * 60); model.back() }
                    .keyboardShortcut(.defaultAction).primaryButton().controlSize(.large)
            }
        }
    }
}

struct BlocklistView: View {
    @Environment(AppModel.self) private var model
    @State private var selection = Set<String>()
    @State private var importing = false
    @State private var importNote: String?

    var body: some View {
        @Bindable var model = model
        let locked = model.isRunning
        SubScreen(title: locked ? "Blocklist (read-only)" : "Blocklist") {
            Picker("List type", selection: Binding(get: { model.mode }, set: { model.setMode($0) })) {
                Text("Blocklist").tag(Mode.blocklist)
                Text("Allowlist").tag(Mode.allowlist)
            }
            .pickerStyle(.segmented).labelsHidden().disabled(locked)
            if locked {
                Text("The list is read-only while a block is running.").foregroundStyle(.secondary)
            } else if let n = importNote {
                Text(n).foregroundStyle(.secondary)
            }
            List(model.entries, id: \.self, selection: $selection) { Text($0).monospaced() }
                .scrollContentBackground(.hidden)
                .contentMargins(.vertical, 8, for: .scrollContent)   // last row ends inside the panel, reads as scrollable
                .overlay { if model.entries.isEmpty { Text("No sites yet").foregroundStyle(.secondary) } }
                .clipShape(RoundedRectangle(cornerRadius: GlassWindow.radius - margin + 16))
                .panel()
                .frame(maxHeight: .infinity)
            HStack(spacing: 8) {
                Button { model.push(.add) } label: { Image(systemName: "plus").frame(width: 20, height: 20) }.accessibilityLabel("Add")
                Button { model.remove(selection); selection = [] } label: { Image(systemName: "minus").frame(width: 20, height: 20) }
                    .accessibilityLabel("Remove").disabled(selection.isEmpty)
                Spacer()
                Button("Import…") { importing = true }
            }
            .secondaryButton().controlSize(.large).disabled(locked)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText, .text]) { result in
            guard case .success(let url) = result else { return }
            let opened = url.startAccessingSecurityScopedResource(); defer { if opened { url.stopAccessingSecurityScopedResource() } }
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { importNote = "That file could not be read as text."; return }
            let r = EntryReport(text: text)
            model.add(r.accepted)
            importNote = "\(r.accepted.count) added, \(r.duplicates) duplicate, \(r.rejected.count) rejected."
        }
    }
}

/// Reached only from the app menu, never from the main screen.
struct EmergencyView: View {
    @Environment(AppModel.self) private var model
    @State private var phrase = ""

    var body: some View {
        SubScreen(title: "Emergency Exit") {
            if !model.isRunning {
                Text("No block is running.").foregroundStyle(.secondary)
            } else if let wait = model.emergencyReady {
                if wait > 0 {
                    Text("You can end the block in \(Duration.clock(wait)).").foregroundStyle(.secondary)
                } else {
                    Text("Type the sentence below exactly to end the block now.").foregroundStyle(.secondary)
                    Text(Constants.emergencyPhrase).textSelection(.enabled)
                    TextField("Sentence", text: $phrase).textFieldStyle(.roundedBorder)
                    Button("End Block Now", role: .destructive) {
                        Task { await model.send(.confirmEmergencyExit(phrase: phrase)); model.goHome() }
                    }
                    .tint(.red).primaryButton().controlSize(.large).disabled(phrase != Constants.emergencyPhrase)
                }
            } else {
                Text("Ending a block early starts a waiting period first. Nothing changes until you finish the steps.").foregroundStyle(.secondary)
                Button("Request Emergency Exit") { Task { await model.send(.requestEmergencyExit) } }.secondaryButton().controlSize(.large)
            }
            Spacer(minLength: 0)
        }
    }
}
