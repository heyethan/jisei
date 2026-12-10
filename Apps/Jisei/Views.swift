import SwiftUI
import UniformTypeIdentifiers
import JiseiClient
import JiseiShared

// Every glass button uses GlassButtonStyle (Motion.swift): tactile press, optional glassEffectID morph.
extension View {
    func primaryButton(tint: Color = .ink, onTint: Color = .inkText, morph: (String, Namespace.ID)? = nil) -> some View {
        buttonStyle(GlassButtonStyle(prominent: true, tint: tint, onTint: onTint, morph: morph))
    }
    func secondaryButton(circle: Bool = false, morph: (String, Namespace.ID)? = nil) -> some View {
        buttonStyle(GlassButtonStyle(circle: circle, morph: morph))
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
        if reduceMotion { return .opacity }   // plain fade, short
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
        .animation(reduceMotion ? M.short : (model.motion == .fade ? M.pill : M.soft), value: screen)
        // the block ended under an extend screen: nothing left to extend
        .onChange(of: model.isRunning) { if !model.isRunning && model.stack.last == .extend { model.goHome() } }
        // whole window is Liquid Glass (macOS 26) or a behind-window blur; title bar blends in via .hiddenTitleBar on the scene
        .background(GlassWindow().ignoresSafeArea())
        .tint(Color.graphite)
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
                    .secondaryButton(circle: true).controlSize(.large)
                    .keyboardShortcut(.cancelAction).accessibilityLabel("Back")
                    .reveal(0.06, x: -12)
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
            Text(model.summary).foregroundStyle(Color.quiet).lineLimit(2).truncationMode(.tail).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            Button(buttonTitle, action: action).secondaryButton().controlSize(.large).reveal(0.18, x: 12)
        }
    }
}

struct Notes: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        if let n = model.daemonNote { Text(n).font(.callout).foregroundStyle(Color.quiet).textSelection(.enabled) }
        else if let e = model.errorNote { Text(e).font(.callout).foregroundStyle(Color.quiet) }
    }
}

struct MainView: View {
    let ns: Namespace.ID
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hold: CGFloat = 0
    @State private var f = 0.0          // slider fraction, follows the value on a slightly overshooting spring
    @State private var intro = 0.0
    private var target: Double { model.stopIndex / Double(Duration.stops.count - 1) }

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 32) {   // idle has less content than running in the same-size window: more air, not empty bands
            HoldPill(ns: ns, progress: $hold).disabled(model.entries.isEmpty)
            VStack(spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(Duration.label(minutes: model.minutes)).font(.title3)
                        .contentTransition(.numericText(value: Double(model.minutes)))
                        .animation(reduceMotion ? nil : M.roll, value: model.minutes)
                    TimelineView(.everyMinute) { ctx in
                        Text("ends \(endsText(ctx.date.addingTimeInterval(Double(model.minutes * 60))))").foregroundStyle(Color.quiet)
                    }
                }
                // no `step:` (macOS draws a tick per step); snap to whole stops in the binding instead
                Slider(value: Binding(get: { model.stopIndex }, set: { model.stopIndex = $0.rounded() }),
                       in: 0...Double(Duration.stops.count - 1)).accessibilityLabel("Block duration")
                    .tint(Ramp.at(target).mid)
            }
            Notes()
            Footer(buttonTitle: "Edit Blocklist") { model.push(.blocklist) }
        }
        .padding(margin)
        .background {
            // fill the whole window (incl. margins + title-bar area); as a padded-content background it stopped
            // at the content edge and showed a hard top line
            Wash(f: f, intro: intro, breathing: !reduceMotion)
                .padding(-margin).ignoresSafeArea()
        }
        .onAppear {
            f = target
            withAnimation(reduceMotion ? M.short : .easeOut(duration: 1.4).delay(0.3)) { intro = 1 }
        }
        .onChange(of: target) { withAnimation(reduceMotion ? M.short : M.dial) { f = target } }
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
                Button("Add to Blocklist") { model.push(.add) }.secondaryButton(morph: ("primary", ns)).reveal(0.12, x: -12)
                Button("Extend Block Timer") { model.push(.extend) }.secondaryButton(morph: ("extend", ns)).reveal(0.18, x: 12)
            }
            .controlSize(.large)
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
                    .disabled(report.accepted.isEmpty || !report.rejected.isEmpty).reveal(0.18, x: 12)
            }
            .animation(M.soft, value: report.rejected.count)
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
                    Text("new end \(endsText((model.endsAt ?? Date()).addingTimeInterval(Double(minutes * 60))))").foregroundStyle(.secondary)
                }
                Slider(value: Binding(get: { index }, set: { index = $0.rounded() }),
                       in: 0...Double(Duration.stops.count - 1)).accessibilityLabel("Extension")
            }
            .padding(16).panel()
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button("Extend") { model.extend(seconds: minutes * 60); model.back() }
                    .keyboardShortcut(.defaultAction).primaryButton().controlSize(.large).reveal(0.18, x: 12)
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
                Button { model.push(.add) } label: { Image(systemName: "plus").frame(width: 14, height: 14) }.accessibilityLabel("Add")
                    .secondaryButton(circle: true).reveal(0.12, x: -12)
                Button { model.remove(selection); selection = [] } label: { Image(systemName: "minus").frame(width: 14, height: 14) }
                    .accessibilityLabel("Remove").disabled(selection.isEmpty)
                    .secondaryButton(circle: true).reveal(0.18, x: -12)
                Spacer()
                Button("Import…") { importing = true }.secondaryButton().reveal(0.18, x: 12)
            }
            .controlSize(.large).disabled(locked)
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
                    .primaryButton(tint: .red, onTint: .white).controlSize(.large).disabled(phrase != Constants.emergencyPhrase)
                }
            } else {
                Text("Ending a block early starts a waiting period first. Nothing changes until you finish the steps.").foregroundStyle(.secondary)
                Button("Request Emergency Exit") { Task { await model.send(.requestEmergencyExit) } }.secondaryButton().controlSize(.large).reveal(0.18, x: 12)
            }
            Spacer(minLength: 0)
        }
    }
}

/// "6:23 pm", "6:23 pm tomorrow", or "6:23 pm Fri" — a 24 h block must not read as today.
func endsText(_ d: Date, calendar: Calendar = .current) -> String {
    if calendar.isDateInToday(d) { return fmt12(d, calendar: calendar) }
    if calendar.isDateInTomorrow(d) { return "\(fmt12(d, calendar: calendar)) tomorrow" }
    return "\(fmt12(d, calendar: calendar)) \(d.formatted(.dateTime.weekday(.abbreviated)))"
}
