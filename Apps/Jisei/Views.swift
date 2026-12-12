import SwiftUI
import UniformTypeIdentifiers
import JiseiClient
import JiseiShared

// Every glass button uses GlassButtonStyle (Motion.swift): tactile press, optional glassEffectID morph.
extension View {
    // focusEffectDisabled: the style draws its own ring (keyboard navigation only)
    func primaryButton(tint: Color = .ink, onTint: Color = .inkText, morph: (String, Namespace.ID)? = nil) -> some View {
        buttonStyle(GlassButtonStyle(prominent: true, tint: tint, onTint: onTint, morph: morph)).focusEffectDisabled()
    }
    func secondaryButton(circle: Bool = false, compact: Bool = false, morph: (String, Namespace.ID)? = nil) -> some View {
        buttonStyle(GlassButtonStyle(circle: circle, compact: compact, morph: morph)).focusEffectDisabled()
    }
}

private let margin: CGFloat = 24

extension View {
    /// A sub-screen's primary button: bottom-right, one 24 pt group gap below the 16 pt-spaced content.
    func actionRow() -> some View { HStack { Spacer(); self }.padding(.top, 8) }
}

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
    case .home: 287     // fit content (tick ruler + one-line footer): 24 pt top and bottom (QA 2026-12-10)
    case .blocklist: 460
    case .running, .add, .extend, .emergency: nil   // running: figure + digits + buttons + footer, plus however many warnings (all shown in full)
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
                case .add: AddView()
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
    // Must equal the system window corner (measured 2026-12-10, macOS 26, hidden title bar: 31 px at 2x = 16 pt).
    // A larger value leaves a band between the window edge and the glass edge: the "double corner".
    static let radius: CGFloat = 16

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

/// Grouped content sits on a glass panel with an 18 pt corner.
extension View {
    @ViewBuilder func panel() -> some View {
        let r: CGFloat = 18   // panel corner; unchanged look (was derived from the old 26 pt window radius)
        if #available(macOS 26, *) { glassEffect(.regular, in: .rect(cornerRadius: r)) }
        else { background(.thinMaterial, in: RoundedRectangle(cornerRadius: r)) }
    }
}

/// Title-bar row: vertically centred on the traffic lights (centre 14 pt from the window top with .hiddenTitleBar),
/// chevron just right of them. Callers ignore the top safe area so this row sits at y = 0.
struct ScreenHeader<Title: View, Trailing: View>: View {
    static var height: CGFloat { 28 }
    @Environment(AppModel.self) private var model
    @ViewBuilder var title: Title
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(spacing: 12) {
            Button { model.back() } label: { Image(systemName: "chevron.left").frame(width: 14, height: 14) }
                .secondaryButton(circle: true, compact: true)
                .keyboardShortcut(.cancelAction).accessibilityLabel("Back")
                .reveal(0.06, x: -12)
            title
            Spacer()
            trailing
        }
        .frame(height: Self.height).padding(.leading, 78).padding(.trailing, margin)
        // macOS 26 traffic lights sit at y = 15.75 pt (measured 2026-12-10), not the bar's 14 pt centre; visual nudge only
        .offset(y: 2)
    }
}

/// Chrome of every pushed screen: header row (back chevron, title), then the content.
struct SubScreen<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScreenHeader { Text(title).font(.headline) } trailing: { EmptyView() }
            VStack(alignment: .leading, spacing: 16) { content }
                .padding(.top, 16).padding([.horizontal, .bottom], margin)
        }
        .ignoresSafeArea(.container, edges: .top)
        // ponytail: the header moved into the title bar, but the content-sized window still reserves that inset,
        // which showed up as an empty band at the bottom; reclaim it. macOS 26 title bar = 32 pt (window 322 pt for
        // 290 pt of content, measured 2026-12-10). Re-measure if the title bar height changes.
        .padding(.bottom, -32)
    }
}

struct Footer: View {
    @Environment(AppModel.self) private var model
    let buttonTitle: String
    let action: () -> Void
    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            // monogram stack + count replaces the text summary (Ethan 2026-12-10)
            if !model.shownEntries.isEmpty { MonogramStack(entries: model.shownEntries, total: model.shownCount) }
            Text(model.siteCount).foregroundStyle(Color.quiet).lineLimit(1)
                .accessibilityLabel(model.summary)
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
        VStack(spacing: 24) {   // idle has less content than running in the same-size window: more air, not empty bands
            HoldPill(ns: ns, progress: $hold).disabled(model.entries.isEmpty)
            VStack(spacing: 16) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(Duration.label(minutes: model.minutes)).font(.title3)
                        .contentTransition(.numericText(value: Double(model.minutes)))
                        .animation(reduceMotion ? nil : M.roll, value: model.minutes)
                    TimelineView(.everyMinute) { ctx in
                        Text("ends \(endsText(ctx.date.addingTimeInterval(Double(model.minutes * 60))))").foregroundStyle(Color.quiet)
                    }
                }
                HStack(spacing: 8) {
                    ForEach([(25, "25m"), (60, "1h"), (120, "2h"), (240, "4h")], id: \.0) { m, label in
                        let on = model.minutes == m
                        Button { model.stopIndex = Double(Duration.index(ofMinutes: m)) } label: { Text(label).frame(maxWidth: .infinity) }
                            .buttonStyle(GlassButtonStyle(prominent: on, tint: Ramp.at(target).mid, onTint: .white)).focusEffectDisabled()
                            .animation(M.snappy, value: on)
                    }
                }
                // tick ruler replaces the slider (Ethan 2026-12-10); one tick per duration stop
                TickRuler(index: $model.stopIndex, count: Duration.stops.count)
                    .onChange(of: model.stopIndex) { haptic(.alignment) }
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
            // the self-hold figure is the timer (Ethan 2026-12-10): arms drain as the block runs; smaller digits under it
            VStack(spacing: 8) {
                // the mark's crop has ~8.6 pt of air above the head at this size; trim it so the visual top sits on 24 pt
                HeldFigure(left: model.left, heat: model.heat, height: 132).padding(.top, -8.6).reveal(0.04)
                Text(Duration.clock(model.remaining))
                    .font(.system(size: 44, weight: .thin).monospacedDigit())
                    .contentTransition(.numericText(countsDown: true))
                    .animation(reduceMotion ? nil : .snappy, value: Int(model.remaining.rounded(.up)))
                    .accessibilityLabel("Time left \(Duration.label(minutes: max(1, Int(model.remaining / 60))))")
            }
            // fixedSize: the group is as wide as the button row; the bar (maxWidth) then matches it exactly
            VStack(spacing: 16) {
                HStack(spacing: 12) {
                    Button("Add to Blocklist") { model.push(.add) }.secondaryButton(morph: ("primary", ns)).reveal(0.12, x: -12)
                    Button("Extend Block Timer") { model.push(.extend) }.secondaryButton(morph: ("extend", ns)).reveal(0.18, x: 12)
                }
                .controlSize(.large)
            }
            .fixedSize(horizontal: true, vertical: false)
            if !model.warnings.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(model.warnings, id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true) }
                }
                .font(.callout).foregroundStyle(Color.quiet).frame(maxWidth: .infinity, alignment: .leading)
            }
            Notes()
            Footer(buttonTitle: "View Blocklist") { model.push(.blocklist) }
        }
        .padding(margin)
        .background { RedWash(left: model.left, heat: model.heat).padding(-margin).ignoresSafeArea() }
    }
}

/// Request lifecycle of a screen's one submit button.
private enum Phase { case idle, busy, done }

/// Elapsed share of the block as a thin capsule in the block's red-ramp colour; glides one second per poll.
struct BlockProgress: View {
    let total: Double, remaining: Double
    var body: some View {
        let p = total > 0 ? min(max(1 - remaining / total, 0), 1) : 0
        let mins = Int((total / 60).rounded())
        let stop = Duration.stops.firstIndex { $0 >= mins } ?? Duration.stops.count - 1
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.12))
                Capsule().fill(Ramp.at(Double(stop) / Double(Duration.stops.count - 1)).mid).frame(width: g.size.width * p)
                    .animation(.linear(duration: 1), value: p)
            }
        }
        .accessibilityHidden(true)
    }
}

struct AddView: View {
    @Environment(AppModel.self) private var model
    @State private var draft = ""
    @State private var problems: [String] = []
    @State private var problemsFor = ""
    @State private var phase = Phase.idle
    @State private var failed = 0
    @FocusState private var focused: Bool

    private func submit() {
        guard phase == .idle else { return }   // Return can fire again while the first call is in flight
        let r = EntryReport(text: QuickAddField.lines(draft))
        problems = r.rejected.map { "\($0.text.prefix(40)): \($0.reason)" }
        draft = r.rejected.map(\.text).joined(separator: " ")   // invalid input stays for correction
        problemsFor = draft
        if !r.rejected.isEmpty { failed += 1 }
        guard !r.accepted.isEmpty else { return }
        phase = .busy
        Task {
            guard await model.addNow(r.accepted) else { phase = .idle; failed += 1; return }
            guard r.rejected.isEmpty else { phase = .idle; return }
            haptic(.generic)
            withAnimation(M.soft) { phase = .done }   // brief inline "Added", then back
            try? await Task.sleep(for: .milliseconds(700))
            model.back()
        }
    }

    var body: some View {
        SubScreen(title: "Add to Blocklist") {
            Text("Add a site, or paste a list.").foregroundStyle(Color.quiet)
            QuickAddField(text: $draft, focus: $focused, failed: failed, onSubmit: submit) { new, old in
                if new.count - old.count > 1, QuickAddField.lines(new).split(separator: "\n").count > 1 { submit() }
            }
            if problemsFor == draft && !problems.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(problems.prefix(3).enumerated()), id: \.offset) { _, p in Text(p) }
                }
                .font(.callout).foregroundStyle(Color.problem).transition(.blurFade)
            }
            Notes()
            Button { submit() } label: {
                ZStack {
                    if phase == .done { Label("Added", systemImage: "checkmark").transition(.blurFade) }
                    else { Text("Add").transition(.blurFade) }
                }
            }
            .keyboardShortcut(.defaultAction).primaryButton().controlSize(.large)
            .pending(model.showSpinner && phase == .busy)
            .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty && phase == .idle)
            .allowsHitTesting(phase == .idle)
            .reveal(0.18, x: 12)
            .actionRow()
        }
        .animation(M.soft, value: problems.count)
        .onAppear { focused = true }
    }
}

struct ExtendView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var index = Double(Duration.index(ofMinutes: 30))
    @State private var phase = Phase.idle
    @State private var failed = 0
    @State private var pulse = false
    @State private var custom = false   // the slider only shows for a custom amount
    @State private var baseEnd: Date?   // frozen on appear: the daemon's new end must not move the figure being confirmed

    private var minutes: Int { Duration.stops[Int(index)] }

    private func apply() {
        guard phase == .idle else { return }
        phase = .busy
        Task {
            if await model.extend(seconds: minutes * 60) {
                haptic(.generic)
                phase = .done; pulse = true
                try? await Task.sleep(for: .milliseconds(550))
                model.back()
            } else { phase = .idle; failed += 1 }
        }
    }

    var body: some View {
        SubScreen(title: "Extend Block Timer") {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 8) {
                    ForEach([(15, "15m"), (30, "30m"), (60, "1h"), (120, "2h")], id: \.0) { m, label in
                        Button(label) { custom = false; index = Double(Duration.index(ofMinutes: m)) }
                            .buttonStyle(GlassButtonStyle(prominent: !custom && m == minutes)).focusEffectDisabled()   // selected preset reads as pressed-in
                    }
                    Button("Custom") { custom = true }
                        .buttonStyle(GlassButtonStyle(prominent: custom)).focusEffectDisabled()
                }
                .animation(M.snappy, value: minutes).animation(M.snappy, value: custom)
                HStack(alignment: .firstTextBaseline) {
                    Text("Add \(Duration.label(minutes: minutes))").font(.title3)
                    Spacer()
                    Text("new end \(endsText((baseEnd ?? model.endsAt ?? Date()).addingTimeInterval(Double(minutes * 60))))")
                        .foregroundStyle(pulse ? Color.problem : Color.quiet)
                        .scaleEffect(pulse && !reduceMotion ? 1.04 : 1, anchor: .trailing)
                        .animation(reduceMotion ? M.short : M.snappy, value: pulse)
                }
                if custom {
                    Slider(value: Binding(get: { index }, set: { index = $0.rounded() }),
                           in: 0...Double(Duration.stops.count - 1)).accessibilityLabel("Extension").transition(.blurFade)
                }
            }
            .animation(reduceMotion ? M.short : M.soft, value: custom)
            .onChange(of: index) { haptic(.alignment) }
            .padding(16).panel()
            Notes()
            Button("Extend") { apply() }
                .keyboardShortcut(.defaultAction).primaryButton().controlSize(.large)
                .pending(model.showSpinner && phase == .busy)
                .allowsHitTesting(phase == .idle)
                .errorFeedback(failed).reveal(0.18, x: 12)
                .actionRow()
        }
        .onAppear { baseEnd = model.endsAt }
    }
}

extension Color {
    /// Neutral graphite monogram fill (blocklist rows, menu-bar panel); white letter holds >= 4.5:1 in both appearances.
    static let monogram = adaptive(light: 0x6B6B70, dark: 0x58585C)
}

struct BlocklistView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selection = Set<String>()
    @State private var anchor: String?    // last plain or ⌘ click; ⇧-click selects the range from here
    @State private var importing = false
    @State private var confirmClear = false
    @State private var importNote: String?
    @State private var draft = ""
    @State private var problems: [String] = []
    @State private var problemsFor = ""
    @State private var searching = false
    @State private var query = ""
    @State private var failed = 0
    @State private var fresh = Set<String>()   // rows added a moment ago: they flash once
    @FocusState private var searchFocused: Bool
    @FocusState private var draftFocused: Bool


    private var visible: [String] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? model.shownEntries : model.shownEntries.filter { $0.lowercased().contains(q) }
    }

    private func flash(_ added: Set<String>) {
        guard !added.isEmpty else { return }
        fresh.formUnion(added)
        Task { try? await Task.sleep(for: .milliseconds(900)); fresh.subtract(added) }
    }

    private func submit() {
        let r = EntryReport(text: QuickAddField.lines(draft))
        let before = Set(model.entries)
        importNote = nil
        withAnimation(reduceMotion ? M.short : M.soft) {
            model.add(r.accepted)
            problems = r.rejected.map { "\($0.text.prefix(40)): \($0.reason)" }
            draft = r.rejected.map(\.text).joined(separator: " ")   // invalid input stays for correction
            problemsFor = draft
        }
        flash(Set(r.accepted).subtracting(before))
        if !r.rejected.isEmpty { failed += 1 }
    }

    private func remove(_ gone: Set<String>) {
        withAnimation(reduceMotion ? M.short : M.soft) { model.remove(gone) }
        selection.subtract(gone)
    }

    /// Finder-style: click selects one, ⌘-click toggles, ⇧-click selects the range from the last click.
    private func select(_ e: String) {
        let mods = NSEvent.modifierFlags
        if mods.contains(.shift), let a = anchor, let i = visible.firstIndex(of: a), let j = visible.firstIndex(of: e) {
            selection.formUnion(visible[min(i, j)...max(i, j)])
        } else if mods.contains(.command) {
            if selection.contains(e) { selection.remove(e) } else { selection.insert(e) }
            anchor = e
        } else {
            selection = [e]; anchor = e
        }
    }

    var body: some View {
        let locked = model.isRunning
        let n = model.shownCount
        VStack(alignment: .leading, spacing: 0) {
            ScreenHeader {
                Text(n == 0 ? "No sites" : n == 1 ? "1 site" : "\(n.formatted()) sites").font(.headline)
                    .contentTransition(.numericText(value: Double(n)))
                    .animation(reduceMotion ? nil : M.roll, value: n)
            } trailing: {
                // borderless menu + our own glass label: .menuStyle(.button) wrapped the circle in ~10 pt of system chrome,
                // which pushed it in from the search button's right edge
                Menu {
                    Button("Import…") { importing = true }
                    Divider()
                    Button("Remove All…", role: .destructive) { confirmClear = true }.disabled(n == 0)
                } label: {
                    Image(systemName: "ellipsis").frame(width: 14, height: 14).padding(7).glass(nil, circle: true).contentShape(Circle())
                }
                .menuStyle(.borderlessButton).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .padding(.trailing, -10)   // ponytail: borderless Menu keeps ~10 pt internal inset; pull it onto the right margin (measured live)
                .accessibilityLabel("More").disabled(locked)
                .reveal(0.18, x: 12)
            }

            VStack(alignment: .leading, spacing: 16) {
                Picker("List type", selection: Binding(get: { model.mode }, set: { model.setMode($0) })) {
                    Text("Block these").tag(Mode.blocklist)
                    Text("Allow only these").tag(Mode.allowlist)
                }
                .pickerStyle(.segmented).labelsHidden().disabled(locked)
                if model.mode == .allowlist {
                    Text("Everything else is blocked.").font(.callout).foregroundStyle(Color.quiet).transition(.blurFade)
                }
                if locked {
                    Text("The list is read-only while a block is running.").font(.callout).foregroundStyle(Color.quiet)
                } else {
                    HStack(spacing: 8) {
                        QuickAddField(text: $draft, focus: $draftFocused, failed: failed, onSubmit: submit) { new, old in
                            // a paste (several characters at once) holding more than one entry is added straight away
                            if new.count - old.count > 1, QuickAddField.lines(new).split(separator: "\n").count > 1 { submit() }
                        }
                        // always shown: it used to appear at 9 sites and narrow the field (a 4 pt layout shift)
                        Button {
                            withAnimation(reduceMotion ? M.short : M.soft) { searching.toggle(); if !searching { query = "" } }
                            searchFocused = searching
                        } label: { Image(systemName: "magnifyingglass").frame(width: 14, height: 14) }
                            .secondaryButton(circle: true).accessibilityLabel("Search")
                    }
                    if searching {
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass").foregroundStyle(Color.quiet).accessibilityHidden(true)
                            TextField("Search sites", text: $query).textFieldStyle(.plain).focused($searchFocused)
                        }
                        .fieldChrome(focused: searchFocused).transition(.blurFade)
                    }
                    if problemsFor == draft && !problems.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(problems.prefix(3).enumerated()), id: \.offset) { _, p in Text(p) }
                        }
                        .font(.callout).foregroundStyle(Color.problem).transition(.blurFade)
                    } else if let note = importNote {
                        Text(note).font(.callout).foregroundStyle(Color.quiet).transition(.blurFade)
                    }
                }
            }
            .padding(.top, 16).padding(.horizontal, margin)
            .animation(reduceMotion ? M.short : M.soft, value: model.mode)
            .animation(reduceMotion ? M.short : M.soft, value: problems.count)
            .animation(reduceMotion ? M.short : M.soft, value: locked)
            .onChange(of: locked) { if locked { searching = false; query = "" } }

            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(visible, id: \.self) { e in
                        SiteRow(entry: e, canEdit: !locked, fresh: fresh.contains(e), selected: selection.contains(e)) { remove([e]) }
                            .onTapGesture { select(e) }
                            .contextMenu { if !locked { Button("Remove", role: .destructive) { remove(selection.contains(e) ? selection : [e]) } } }
                    }
                }
                .padding(.horizontal, 8).padding(.bottom, margin)   // rows start exactly at `margin`; the hover capsule bleeds 8 pt into the clip
            }
            .noTopEdgeEffect()
            .padding(.horizontal, margin - 8).padding(.top, 24)
            .focusable().focusEffectDisabled()
            .onDeleteCommand { if !locked { remove(selection) } }
            .overlay {
                if n == 0 {
                    VStack(spacing: 4) {
                        Text("No sites yet").font(.headline)
                        Text("Add one above, or import a list.").foregroundStyle(Color.quiet)
                    }
                } else if visible.isEmpty {
                    Text("No matches").foregroundStyle(Color.quiet)
                }
            }
            // only the BOTTOM edge fades, so the last row never reads as cut off
            .mask { VStack(spacing: 0) { Rectangle(); LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 24) } }
            .frame(maxHeight: .infinity)
        }
        .ignoresSafeArea(.container, edges: .top)
        .confirmationDialog("Remove all \(n.formatted()) site\(n == 1 ? "" : "s")?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Remove All", role: .destructive) { remove(Set(model.entries)) }
        } message: { Text("This clears the whole list.") }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText, .text]) { result in
            guard case .success(let url) = result else { return }
            let opened = url.startAccessingSecurityScopedResource(); defer { if opened { url.stopAccessingSecurityScopedResource() } }
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { importNote = "That file could not be read as text."; failed += 1; return }
            let r = EntryReport(text: text)
            let before = Set(model.entries)
            withAnimation(reduceMotion ? M.short : M.soft) {
                model.add(r.accepted)
                importNote = "\(r.accepted.count) added, \(r.duplicates) duplicate, \(r.rejected.count) rejected."
            }
            flash(Set(r.accepted).subtracting(before))
        }
    }
}

/// The quick-add field shared by the Blocklist and Add screens: glass capsule, hover, focus outline, shake on invalid input.
struct QuickAddField: View {
    @Binding var text: String
    var focus: FocusState<Bool>.Binding
    var failed: Int
    var onSubmit: () -> Void
    var onChange: (_ new: String, _ old: String) -> Void
    /// Commas, semicolons and spaces separate entries like newlines do (pasted lists).
    static func lines(_ s: String) -> String { String(s.map { ",; \t".contains($0) ? "\n" : $0 }) }
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "plus").foregroundStyle(Color.quiet).accessibilityHidden(true)
            TextField("Add a site or *.domain", text: $text).textFieldStyle(.plain).focused(focus)
                .autocorrectionDisabled().onSubmit(onSubmit)
                .onChange(of: text) { old, new in onChange(new, old) }
        }
        .fieldChrome(focused: focus.wrappedValue).errorFeedback(failed)
    }
}

private extension View {
    /// macOS 26 draws a soft scroll-edge blur under whatever sits above a list; here it hid the first row.
    @ViewBuilder func noTopEdgeEffect() -> some View {
        if #available(macOS 26, *) { scrollEdgeEffectHidden(true, for: .top) } else { self }
    }
}

private struct SiteRow: View {
    let entry: String
    let canEdit: Bool
    let fresh: Bool
    let selected: Bool
    let remove: () -> Void
    @State private var hover = false
    @State private var flash = 0.0

    /// First letter of the registrable domain: drop a wildcard or www prefix.
    private var letter: String { monogram(entry) }

    var body: some View {
        HStack(spacing: 10) {
            MonogramFace(text: letter, symbol: monogramSymbol(entry)).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 22, height: 22).background(Circle().fill(Color.monogram)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(entry).lineLimit(1).truncationMode(.middle).help(entry)
                if entry.hasPrefix("*.") { Text("All subdomains").font(.caption).foregroundStyle(Color.quiet) }
            }
            Spacer(minLength: 8)
            if canEdit {
                Button(action: remove) {
                    Image(systemName: "xmark").font(.caption.weight(.semibold))
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(QuietButtonStyle(visible: hover)).focusEffectDisabled().accessibilityLabel("Remove \(entry)")
            }
        }
        .padding(.vertical, 3)
        .background {
            Group {
            Capsule().fill(Color.primary.opacity(selected ? 0.12 : hover ? 0.06 : 0)).animation(M.snappy, value: hover)
            Capsule().fill(Color(hex: 0xF87171).opacity(0.4 * flash))   // added just now: red flash fades over 0.6 s
            }.padding(.horizontal, -8)
        }
        // (the highlight capsules above bleed 8 pt past the row so the monogram sits on the field's left edge)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onAppear {
            guard fresh else { return }
            flash = 1
            withAnimation(.easeOut(duration: 0.6)) { flash = 0 }
        }
    }
}

/// Reached only from the app menu, never from the main screen.
struct EmergencyView: View {
    @Environment(AppModel.self) private var model
    @State private var phrase = ""
    @State private var busy = false
    @State private var failed = 0

    private func run(_ req: Request, thenHome: Bool) {
        guard !busy else { return }
        busy = true
        Task {
            let ok = await model.send(req)?.ok == true
            if ok { if thenHome { haptic(.generic); model.goHome() } } else { failed += 1 }
            busy = false
        }
    }

    var body: some View {
        SubScreen(title: "Emergency Exit") {
            if !model.isRunning {
                Text("No block is running.").foregroundStyle(Color.quiet)
            } else if let wait = model.emergencyReady {
                if wait > 0 {
                    Text("You can end the block in \(Duration.clock(wait)).").foregroundStyle(Color.quiet)
                } else {
                    Text("Type the sentence below exactly to end the block now.").foregroundStyle(Color.quiet)
                    Text(Constants.emergencyPhrase).textSelection(.enabled)
                    TextField("Sentence", text: $phrase).textFieldStyle(.roundedBorder)
                    Button("End Block Now", role: .destructive) { run(.confirmEmergencyExit(phrase: phrase), thenHome: true) }
                        .primaryButton(tint: .red, onTint: .white).controlSize(.large)
                        .pending(model.showSpinner && busy).disabled(phrase != Constants.emergencyPhrase)
                        .allowsHitTesting(!busy).errorFeedback(failed)
                        .actionRow()
                }
            } else {
                Text("You'll wait \(Duration.label(minutes: max(1, model.emergencyDelay / 60))), then type a sentence. The block stays on until then.").foregroundStyle(Color.quiet)
                Button("Request Emergency Exit") { run(.requestEmergencyExit, thenHome: false) }
                    .secondaryButton().controlSize(.large).pending(model.showSpinner && busy)
                    .allowsHitTesting(!busy).errorFeedback(failed).reveal(0.18, x: 12)
                    .actionRow()
            }
            Notes()
        }
    }
}

/// "6:23 pm", "6:23 pm tomorrow", or "6:23 pm Fri" — a 24 h block must not read as today.
/// First letter of the registrable domain: drop a wildcard or www prefix. Blocklist rows and the menu-bar panel.
func monogram(_ entry: String) -> String {
    var s = Substring(entry)
    if s.hasPrefix("*.") { s = s.dropFirst(2) }
    if s.hasPrefix("www.") { s = s.dropFirst(4) }
    return s.first.map { String($0).uppercased() } ?? "?"
}

/// SF Symbol for entries whose first character says nothing: punycode or non-ASCII hosts ("globe"), IP literals and CIDRs ("network").
func monogramSymbol(_ entry: String) -> String? {
    var s = Substring(entry)
    if s.hasPrefix("*.") { s = s.dropFirst(2) }
    if s.hasPrefix("www.") { s = s.dropFirst(4) }
    if s.hasPrefix("[") || s.contains(":") || s.range(of: #"^\d{1,3}(\.\d{1,3}){3}(/\d+)?$"#, options: .regularExpression) != nil { return "network" }
    if s.hasPrefix("xn--") || s.first.map({ !$0.isASCII }) == true { return "globe" }
    return nil
}

func endsText(_ d: Date, calendar: Calendar = .current) -> String {
    if calendar.isDateInToday(d) { return fmt12(d, calendar: calendar) }
    if calendar.isDateInTomorrow(d) { return "\(fmt12(d, calendar: calendar)) tomorrow" }
    return "\(fmt12(d, calendar: calendar)) \(d.formatted(.dateTime.weekday(.abbreviated)))"
}
