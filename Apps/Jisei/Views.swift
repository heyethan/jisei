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

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var ns
    var body: some View {
        GlassGroup {
            if model.isRunning { TimerView(ns: ns) } else { MainView(ns: ns) }
        }
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97)))
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .smooth, value: model.isRunning)
            .padding(margin)
            // compact and a bit taller; same size idle and running so the window never jumps
            .frame(width: 400, height: 320)
            // whole window is frosted glass: a behind-window blur (what Finder's sidebar / Control Center use);
            // title bar blends in via .hiddenTitleBar on the scene
            .background(FrostedWindow().ignoresSafeArea())
    }
}

/// Behind-window blur for the whole window; clears the window's own opaque fill so the desktop shows through.
struct FrostedWindow: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow; v.blendingMode = .behindWindow; v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {
        DispatchQueue.main.async {
            guard let w = v.window else { return }
            w.isOpaque = false; w.backgroundColor = .clear; w.titlebarAppearsTransparent = true
        }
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
    @Environment(\.openWindow) private var openWindow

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
            Footer(buttonTitle: "Edit Blocklist") { openWindow(id: "blocklist") }
        }
    }
}

struct TimerView: View {
    let ns: Namespace.ID
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openWindow) private var openWindow
    @State private var adding = false
    @State private var extending = false

    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: Glyph.timer).font(.title).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(Duration.clock(model.remaining))
                .font(.system(size: 72, weight: .thin).monospacedDigit())
                .contentTransition(.numericText(countsDown: true))
                .animation(reduceMotion ? nil : .snappy, value: Int(model.remaining.rounded(.up)))
                .accessibilityLabel("Time left \(Duration.label(minutes: max(1, Int(model.remaining / 60))))")
            HStack(spacing: 12) {
                Button("Add to Blocklist") { adding = true }.morph("add", ns)
                Button("Extend Block Timer") { extending = true }.morph("extend", ns)
            }
            .secondaryButton().controlSize(.large)
            if !model.warnings.isEmpty { Text(model.warnings.joined(separator: " ")).font(.callout).foregroundStyle(.secondary) }
            Notes()
            Footer(buttonTitle: "View Blocklist") { openWindow(id: "blocklist") }
        }
        .sheet(isPresented: $adding) { AddSheet { model.add($0) } }
        .sheet(isPresented: $extending) { ExtendSheet() }
    }
}

/// Inner shape follows the container's corner radius: concentric on macOS 26, window radius minus padding before.
struct Outline: View {
    var body: some View {
        if #available(macOS 26, *) { ConcentricRectangle().stroke(.quaternary) } else { RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary) }
    }
}

struct AddSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    let onAdd: ([String]) -> Void

    var body: some View {
        let report = EntryReport(text: text)
        VStack(alignment: .leading, spacing: 16) {
            Text("Add to Blocklist").font(.headline)
            Text("One domain per line.").foregroundStyle(.secondary)
            TextEditor(text: $text).font(.body.monospaced()).frame(height: 110)
                .overlay { Outline() }
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(report.rejected.prefix(3).enumerated()), id: \.offset) { _, r in
                    Label("\(r.text.prefix(40)): \(r.reason)", systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.secondary)
                }
            }
            .frame(minHeight: 20, alignment: .topLeading)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction).secondaryButton()
                Button("Add") { onAdd(report.accepted); dismiss() }
                    .keyboardShortcut(.defaultAction).primaryButton()
                    .disabled(report.accepted.isEmpty || !report.rejected.isEmpty)
            }
            .controlSize(.large)
            .animation(.smooth, value: report.rejected.count)
        }
        .padding(margin).frame(width: 420)
    }
}

struct ExtendSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var index = Double(Duration.index(ofMinutes: 30))

    private var minutes: Int { Duration.stops[Int(index)] }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Extend Block Timer").font(.headline)
            HStack(spacing: 8) {
                ForEach([15, 30, 60, 120], id: \.self) { m in
                    Button(Duration.label(minutes: m)) { index = Double(Duration.index(ofMinutes: m)) }.secondaryButton()
                }
            }
            .controlSize(.regular)
            HStack(alignment: .firstTextBaseline) {
                Text("Add \(Duration.label(minutes: minutes))").font(.title3)
                Spacer()
                Text("new end \(fmt12((model.endsAt ?? Date()).addingTimeInterval(Double(minutes * 60))))").foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { index }, set: { index = $0.rounded() }),
                   in: 0...Double(Duration.stops.count - 1)).accessibilityLabel("Extension")
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction).secondaryButton()
                Button("Extend") { model.extend(seconds: minutes * 60); dismiss() }.keyboardShortcut(.defaultAction).primaryButton()
            }
            .controlSize(.large)
        }
        .padding(margin).frame(width: 460)
    }
}

struct BlocklistView: View {
    @Environment(AppModel.self) private var model
    @State private var selection = Set<String>()
    @State private var adding = false
    @State private var importing = false
    @State private var importNote: String?

    var body: some View {
        @Bindable var model = model
        let locked = model.isRunning
        VStack(spacing: 12) {
            Picker("List type", selection: Binding(get: { model.mode }, set: { model.setMode($0) })) {
                Text("Blocklist").tag(Mode.blocklist)
                Text("Allowlist").tag(Mode.allowlist)
            }
            .pickerStyle(.segmented).labelsHidden().disabled(locked)
            if locked {
                Text("The list is read-only while a block is running.").foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            } else if let n = importNote {
                Text(n).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
            List(model.entries, id: \.self, selection: $selection) { Text($0).monospaced() }
                .frame(minHeight: 200)
                .overlay { if model.entries.isEmpty { Text("No sites yet").foregroundStyle(.secondary) } }
            HStack(spacing: 8) {
                Button { adding = true } label: { Image(systemName: "plus").frame(width: 20, height: 20) }.accessibilityLabel("Add")
                Button { model.remove(selection); selection = [] } label: { Image(systemName: "minus").frame(width: 20, height: 20) }
                    .accessibilityLabel("Remove").disabled(selection.isEmpty)
                Spacer()
                Button("Import…") { importing = true }
            }
            .secondaryButton().controlSize(.large).disabled(locked)
        }
        .padding(margin).frame(minWidth: 380, minHeight: 380)
        .sheet(isPresented: $adding) { AddSheet { model.add($0) } }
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

/// Reached only from the app menu, never from the main windows.
struct EmergencyView: View {
    @Environment(AppModel.self) private var model
    @State private var phrase = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Emergency Exit").font(.headline)
            if !model.isRunning {
                Text("No block is running.").foregroundStyle(.secondary)
            } else if let wait = model.emergencyReady {
                if wait > 0 {
                    Text("You can end the block in \(Duration.clock(wait)).").foregroundStyle(.secondary)
                } else {
                    Text("Type the sentence below exactly to end the block now.").foregroundStyle(.secondary)
                    Text(Constants.emergencyPhrase).textSelection(.enabled)
                    TextField("Sentence", text: $phrase).textFieldStyle(.roundedBorder)
                    Button("End Block Now", role: .destructive) { Task { await model.send(.confirmEmergencyExit(phrase: phrase)) } }
                        .tint(.red).primaryButton().controlSize(.large).disabled(phrase != Constants.emergencyPhrase)
                }
            } else {
                Text("Ending a block early starts a waiting period first. Nothing changes until you finish the steps.").foregroundStyle(.secondary)
                Button("Request Emergency Exit") { Task { await model.send(.requestEmergencyExit) } }.secondaryButton().controlSize(.large)
            }
        }
        .padding(margin).frame(width: 420, alignment: .leading)
    }
}
