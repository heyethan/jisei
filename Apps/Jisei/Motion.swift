import SwiftUI

// Motion language ported from the "Liquid Voice" pill (springs, jelly, staged control reveal, tactile press, breathe)
// and the "Thermal Dial" (colour wash that rises with the value). Native SwiftUI only; the glass itself is system Liquid Glass.

enum M {
    static let pill = Animation.interpolatingSpring(stiffness: 260, damping: 24)     // shape size changes
    static let snappy = Animation.interpolatingSpring(stiffness: 420, damping: 30)   // quick UI
    static let soft = Animation.interpolatingSpring(stiffness: 260, damping: 26)     // controls appearing
    static let drop = Animation.interpolatingSpring(stiffness: 180, damping: 15)     // entrance, forms like a drop
    static let dial = Animation.interpolatingSpring(stiffness: 170, damping: 15)     // value follows, slight overshoot
    static let press = Animation.interpolatingSpring(stiffness: 600, damping: 30)
    static let release = Animation.interpolatingSpring(stiffness: 500, damping: 18)
    static let roll = Animation.interpolatingSpring(stiffness: 600, damping: 34)
    static func ease(_ d: Double) -> Animation { .timingCurve(0.22, 1, 0.36, 1, duration: d) }
    static let short = Animation.easeOut(duration: 0.15)   // Reduce Motion: plain fades only
}

extension Color {
    init(hex: UInt32) { self.init(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255) }
    /// Light/dark pair resolved by the effective appearance (so it also follows a window-level appearance override).
    static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { a in
            let h = a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(red: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: 1)
        })
    }
    /// Monochrome base: the pill / prominent buttons are black in light mode and near-white in dark mode; `inkText` sits on them.
    static let ink = adaptive(light: 0x111111, dark: 0xF2F2F2)
    static let inkText = adaptive(light: 0xFFFFFF, dark: 0x111111)
    /// App-wide tint (slider, segmented selection, focus ring): neutral graphite, never the system blue.
    static let graphite = adaptive(light: 0x3A3A3C, dark: 0xD1D1D6)
    /// Body text on the red wash: primary at 0.78 keeps >= 4.5:1 where .secondary would not (computed, not rendered).
    static let quiet = Color.primary.opacity(0.78)
}

extension Color {
    /// Inline validation text and error outlines: red spectrum, never amber/blue.
    static let problem = adaptive(light: 0xDC2626, dark: 0xF87171)
}

/// One place for haptics (trackpad only; a no-op elsewhere).
func haptic(_ p: NSHapticFeedbackManager.FeedbackPattern) {
    NSHapticFeedbackManager.defaultPerformer.perform(p, performanceTime: .now)
}

/// Keyboard focus ring for custom controls: only with Full Keyboard Access, like system rings.
var showsFocusRing: Bool { NSApplication.shared.isFullKeyboardAccessEnabled }

private struct PendingKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// A glass button in this state swaps its label for a small spinner (set after a 300 ms wait, see AppModel.showSpinner).
    var pending: Bool { get { self[PendingKey.self] } set { self[PendingKey.self] = newValue } }
}
extension View { func pending(_ on: Bool) -> some View { environment(\.pending, on) } }

/// Error feedback: three small horizontal shakes on a spring, or (Reduce Motion) a brief red outline. Bump `trigger` to fire.
struct ErrorFeedback: ViewModifier {
    let trigger: Int
    var shape: AnyShape = AnyShape(Capsule())
    @Environment(\.accessibilityReduceMotion) private var rm
    @State private var shakes: CGFloat = 0
    @State private var outline = 0.0
    func body(content: Content) -> some View {
        content
            .modifier(ShakeEffect(t: shakes))
            .overlay { shape.stroke(Color.problem, lineWidth: 1.5).opacity(outline).allowsHitTesting(false) }
            .onChange(of: trigger) {
                haptic(.generic)
                if rm {
                    outline = 1
                    withAnimation(.easeOut(duration: 0.6)) { outline = 0 }
                } else {
                    withAnimation(.interpolatingSpring(stiffness: 500, damping: 14)) { shakes += 1 }
                }
            }
    }
}
struct ShakeEffect: GeometryEffect {
    var t: CGFloat
    var animatableData: CGFloat { get { t } set { t = newValue } }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 5 * sin(t * .pi * 6), y: 0))   // 3 swings per unit
    }
}
extension View {
    func errorFeedback(_ trigger: Int, shape: AnyShape = AnyShape(Capsule())) -> some View { modifier(ErrorFeedback(trigger: trigger, shape: shape)) }
}

/// Text field chrome: glass capsule that brightens on hover and shows an outline while focused (keyboard or click).
struct FieldChrome: ViewModifier {
    var focused: Bool
    @Environment(\.isEnabled) private var enabled
    @State private var hover = false
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 14).padding(.vertical, 8).glass(nil)
            .overlay(Capsule().fill(Color.primary.opacity(hover && enabled ? 0.07 : 0)).allowsHitTesting(false))
            .overlay(Capsule().strokeBorder(Color.graphite, lineWidth: 1.5).opacity(focused ? 1 : 0).allowsHitTesting(false))
            .animation(M.snappy, value: hover).animation(M.snappy, value: focused)
            .onHover { hover = $0 }
    }
}
extension View { func fieldChrome(focused: Bool) -> some View { modifier(FieldChrome(focused: focused)) } }

/// Label swap: opacity + blur 6 -> 0 (used with .id(text) in a ZStack, so old and new cross-fade in place).
struct BlurFade: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View { content.opacity(on ? 0 : 1).blur(radius: on ? 6 : 0) }
}
extension AnyTransition {
    static var blurFade: AnyTransition { .modifier(active: BlurFade(on: true), identity: BlurFade(on: false)) }
}

// MARK: Reveal (controls show: opacity/blur on the ease curve, scale/offset on SOFT; stagger via delay)

struct Reveal: ViewModifier {
    let delay: Double, x: CGFloat
    @Environment(\.accessibilityReduceMotion) private var rm
    @State private var shown = false
    func body(content: Content) -> some View {
        let calm = shown || rm
        content
            .opacity(shown ? 1 : 0).animation(rm ? M.short : M.ease(0.22), value: shown)
            .blur(radius: calm ? 0 : 4).animation(M.ease(0.22), value: shown)
            .scaleEffect(calm ? 1 : 0.6).animation(M.soft, value: shown)
            .offset(x: calm ? 0 : x).animation(M.soft, value: shown)
            .task { try? await Task.sleep(for: .seconds(rm ? 0 : delay)); shown = true }
    }
}

extension View {
    /// Left controls pass x: -12, right controls +12; related controls stagger ~0.06 s (cancel 0.12, action 0.18).
    func reveal(_ delay: Double = 0, x: CGFloat = 0) -> some View { modifier(Reveal(delay: delay, x: x)) }
}

// MARK: Glass button with tactile press

struct GlassButtonStyle: ButtonStyle {
    var prominent = false, circle = false, compact = false   // compact: 24 pt circle for title-bar buttons (fits the 28 pt bar with air)
    var tint: Color = .ink
    var onTint: Color = .inkText
    var morph: (String, Namespace.ID)?
    func makeBody(configuration: Configuration) -> some View { GlassBody(configuration: configuration, s: self) }

    struct GlassBody: View {
        let configuration: Configuration
        let s: GlassButtonStyle
        @Environment(\.controlSize) private var size
        @Environment(\.isEnabled) private var enabled
        @Environment(\.isFocused) private var focused
        @Environment(\.pending) private var pending
        @Environment(\.accessibilityReduceMotion) private var rm
        @State private var hover = false
        var body: some View {
            let big = size == .large || size == .extraLarge
            let pressed = configuration.isPressed
            let shape = s.circle ? AnyShape(Circle()) : AnyShape(Capsule())
            let hx: CGFloat = s.circle ? (s.compact ? 5 : 10) : (big ? 16 : 12)
            let vy: CGFloat = s.circle ? (s.compact ? 5 : 10) : (big ? 8 : 5)
            let washOn = hover && enabled && !pressed
            let wash: Color = (s.prominent ? s.onTint : Color.primary).opacity(washOn ? 0.09 : 0)
            let ring = focused && enabled && showsFocusRing
            configuration.label
                .opacity(pending ? 0 : 1)
                .overlay { if pending { ProgressView().controlSize(.small) } }
                .foregroundStyle(s.prominent ? s.onTint : Color.primary)
                .padding(.horizontal, hx).padding(.vertical, vy)
                .glass(s.prominent ? s.tint : nil, circle: s.circle, morph: s.morph)
                // hover: a faint wash (white on the dark prominent glass in light mode would vanish, so use the label colour)
                .overlay(shape.fill(wash).allowsHitTesting(false))
                // own focus ring, keyboard navigation only (the system one ignores the glass shape)
                .overlay(shape.stroke(Color.graphite, lineWidth: 2).padding(-3).opacity(ring ? 1 : 0).allowsHitTesting(false))
                .contentShape(shape)
                .onHover { hover = $0 }
                .animation(rm ? nil : M.snappy, value: hover)
                .scaleEffect(pressed && !rm ? 0.92 : 1)
                .animation(rm ? nil : (pressed ? M.press : M.release), value: pressed)
                .opacity(enabled ? 1 : 0.45)
        }
    }
}

/// Bare icon button (row ×): quiet by default, tints red-spectrum on hover, presses like the glass buttons.
struct QuietButtonStyle: ButtonStyle {
    var visible = true
    func makeBody(configuration: Configuration) -> some View { Inner(configuration: configuration, visible: visible) }
    struct Inner: View {
        let configuration: Configuration
        let visible: Bool
        @Environment(\.isFocused) private var focused
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var rm
        @State private var hover = false
        var body: some View {
            let pressed = configuration.isPressed
            let ring = focused && enabled && showsFocusRing
            configuration.label
                .foregroundStyle(hover || pressed ? Color.problem : Color.secondary)
                .background(Circle().fill(Color.problem.opacity(hover || pressed ? 0.12 : 0)))
                .overlay(Circle().strokeBorder(Color.graphite, lineWidth: 2).padding(-2).opacity(ring ? 1 : 0))
                .contentShape(Circle())
                .onHover { hover = $0 }
                .scaleEffect(pressed && !rm ? 0.92 : 1)
                .animation(rm ? nil : (pressed ? M.press : M.release), value: pressed)
                .animation(M.snappy, value: hover)
                .opacity(visible || ring ? (enabled ? 1 : 0.45) : 0)
                .animation(M.snappy, value: visible)
        }
    }
}

extension View {
    /// Liquid Glass capsule/circle (material fallback before macOS 26), optionally tinted and morph-tagged.
    @ViewBuilder func glass(_ tint: Color?, circle: Bool = false, morph: (String, Namespace.ID)? = nil) -> some View {
        let shape = circle ? AnyShape(Circle()) : AnyShape(Capsule())
        if #available(macOS 26, *) {
            let g = tint.map { Glass.regular.tint($0) } ?? Glass.regular
            if let morph { glassEffect(g, in: shape).glassEffectID(morph.0, in: morph.1) } else { glassEffect(g, in: shape) }
        } else {
            background(shape.fill(tint ?? Color.clear)).background(.thinMaterial, in: shape)
        }
    }
}

// MARK: Jelly (trade height for width by width velocity)

final class JellyTracker { var last: CGFloat?; var t: CFTimeInterval = 0; var squash: CGFloat = 0 }

struct Jelly: ViewModifier, Animatable {
    var width: CGFloat, height: CGFloat
    let tracker: JellyTracker
    let enabled: Bool
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(width, height) }
        set {
            let now = CACurrentMediaTime()
            if let l = tracker.last, now > tracker.t, now - tracker.t < 0.1 {
                tracker.squash = min(max((newValue.first - l) / CGFloat(now - tracker.t) / 5200, -0.14), 0.14)
            } else { tracker.squash = 0 }
            tracker.last = newValue.first; tracker.t = now
            width = newValue.first; height = newValue.second
        }
    }
    func body(content: Content) -> some View {
        let s = enabled ? tracker.squash : 0
        content.frame(width: width, height: height).scaleEffect(x: 1 + s * 0.25, y: 1 - s)
    }
}

// MARK: Hold to Start

struct HoldSurface<Label: View>: View, Animatable {
    var progress: CGFloat
    let ns: Namespace.ID
    @ViewBuilder var label: (Color) -> Label
    @Environment(\.accessibilityReduceMotion) private var rm
    @Environment(\.isEnabled) private var enabled
    var animatableData: CGFloat { get { progress } set { progress = newValue } }
    var body: some View {
        HoldFill(progress: progress, flows: !rm)
        // solid base: the tinted glass alone rendered mid-grey (no label contrast) and ignores .opacity, so enabled looked disabled.
        // Enabled = ink; disabled = a faint neutral with a muted label.
        .background(Capsule().fill(enabled ? Color.ink : Color.primary.opacity(0.14)))
        // the label lives INSIDE the glass; ink-coloured on the base, white where the fill has passed (the base is near-white in dark mode)
        .overlay { label(enabled ? .inkText : Color.quiet.opacity(0.6)) }
        .overlay { GeometryReader { g in label(.white).frame(width: g.size.width, height: g.size.height).mask(alignment: .leading) { Rectangle().frame(width: g.size.width * progress) } } }
        .glass(Color.ink, morph: ("primary", ns))
    }
}

struct HaloValues { var scale = 1.0, opacity = 0.0 }

struct HoldPill: View {
    static let messages = ["Hold to Start", "Keep holding…", "Locking in…", "No going back."]
    static let holdSeconds = 2.0

    let ns: Namespace.ID
    @Binding var progress: CGFloat
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var rm
    @Environment(\.isEnabled) private var enabled
    @State private var holding = false
    @State private var completed = false
    @State private var stage = 0          // index into messages while holding
    @State private var dragCancelled = false
    @State private var formed = false
    @State private var labelShown = false
    @State private var breathe = 0
    @State private var pulse = 0
    @State private var task: Task<Void, Never>?
    @State private var tracker = JellyTracker()
    @State private var hover = false
    @State private var failed = 0
    @FocusState private var focused: Bool

    private var text: String { completed ? "✓ Blocking" : Self.messages[holding ? stage : 0] }

    /// Width springs to fit the current label (centred): text width + 32 pt each side.
    private func fitWidth(_ s: String) -> CGFloat {
        let f = NSFont.systemFont(ofSize: NSFont.preferredFont(forTextStyle: .title3).pointSize, weight: .semibold)
        return ceil((s as NSString).size(withAttributes: [.font: f]).width) + 64
    }

    private func labelView(_ c: Color) -> some View {
        ZStack {
            Text(text).id(text).font(.title3.weight(.semibold)).foregroundStyle(c).shadow(color: c == .white ? .black.opacity(0.35) : .clear, radius: 2).lineLimit(1).fixedSize()
                .transition(rm ? .opacity : .blurFade)
        }
        .animation(rm ? M.short : .easeOut(duration: 0.25), value: text)
        .opacity(labelShown ? 1 : 0).animation(rm ? M.short : M.ease(0.22), value: labelShown)
        .scaleEffect(labelShown || rm ? 1 : 0.4).animation(M.soft, value: labelShown)
    }

    var body: some View {
        let amp: Double = rm ? 0 : 1
        HoldSurface(progress: progress, ns: ns) { labelView($0) }
        // own focus ring: the system one is laid out at the pill's 16 pt pre-formed size and never follows it
        // shown only for keyboard navigation, like system focus rings (not on every launch)
        .overlay(Capsule().strokeBorder(Color.graphite, lineWidth: 2).padding(-4)
            .opacity(focused && NSApplication.shared.isFullKeyboardAccessEnabled ? 1 : 0))
        .overlay(Capsule().fill(Color.inkText.opacity(hover && enabled && !holding && !completed ? 0.1 : 0)).allowsHitTesting(false))
        .animation(M.snappy, value: hover)
        .onHover { hover = $0 }
        .modifier(Jelly(width: formed ? fitWidth(text) : 16, height: formed ? 52 : 16, tracker: tracker, enabled: !rm))
        .errorFeedback(failed)
        // completion halo: thin ring scaling 1.0 -> 1.15 while fading out
        .overlay {
            Capsule().strokeBorder(Color.ink.opacity(0.6), lineWidth: 1.5)
                .keyframeAnimator(initialValue: HaloValues(), trigger: pulse) { c, v in c.scaleEffect(v.scale).opacity(v.opacity * amp) } keyframes: { _ in
                    KeyframeTrack(\.scale) { CubicKeyframe(1.15, duration: 0.5) }
                    KeyframeTrack(\.opacity) { LinearKeyframe(1, duration: 0.05); CubicKeyframe(0, duration: 0.45) }
                }
                .allowsHitTesting(false)
        }
        .keyframeAnimator(initialValue: 0.0, trigger: breathe) { c, y in c.offset(y: y * amp) } keyframes: { _ in
            KeyframeTrack { CubicKeyframe(2.5, duration: 0.2); CubicKeyframe(0, duration: 0.25) }   // breathe
        }
        .scaleEffect(holding && !rm ? 0.92 : 1).animation(rm ? nil : (holding ? M.press : M.release), value: holding)
        .opacity(enabled ? 1 : 0.45)
        .contentShape(Capsule())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { v in
                if hypot(v.translation.width, v.translation.height) > 30 { dragCancelled = true; cancel(); return }
                if !dragCancelled { begin() }
            }
            .onEnded { _ in dragCancelled = false; end() })
        .focusable(enabled)
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(keys: [.return, .space], phases: [.down, .up]) { p in
            if p.phase == .down { begin() } else if p.phase == .up { end() }
            return .handled
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Start block").accessibilityHint("Press and hold to start")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { breathe += 1; Task { _ = await model.start() } }   // assistive tech cannot hold
        .onAppear {
            if rm { formed = true; withAnimation(M.short) { labelShown = true }; return }
            withAnimation(M.drop) { formed = true }
            Task { try? await Task.sleep(for: .seconds(0.2)); labelShown = true }
            // demo-only: freeze mid-hold for screenshots (JISEI_DEMO_HOLD=0.0…0.99); no timer, no start
            if model.isDemo, let h = ProcessInfo.processInfo.environment["JISEI_DEMO_HOLD"].flatMap(Double.init) {
                holding = true; stage = min(Self.messages.count - 1, Int(h * Double(Self.messages.count))); progress = h
            }
        }
    }

    private func begin() {
        guard enabled, !holding, !completed else { return }
        holding = true
        withAnimation(.linear(duration: Self.holdSeconds)) { progress = 1 }
        // one message swap (+ tick) per quarter of the hold: 0.5 s, 1.0 s, 1.5 s; the fourth tick is completion at 2.0 s
        let step = Self.holdSeconds / Double(Self.messages.count)
        task = Task {
            for i in 1...Self.messages.count {
                try? await Task.sleep(for: .seconds(step))
                guard !Task.isCancelled else { return }
                if i < Self.messages.count { withAnimation(rm ? M.short : M.pill) { stage = i }; haptic(.levelChange) } else { await finish() }
            }
        }
    }

    private func finish() async {
        withAnimation(rm ? M.short : M.pill) { completed = true; holding = false }
        pulse += 1; haptic(.generic); breathe += 1
        try? await Task.sleep(for: .seconds(0.3))
        if await !model.start() {   // daemon refused or silent: the note says why; the pill springs back and shakes
            withAnimation(rm ? M.short : M.pill) { completed = false }
            failed += 1
        }
        try? await Task.sleep(for: .seconds(0.5))
        withAnimation(M.snappy) { progress = 0 }
        stage = 0
    }

    private func end() {
        if completed { withAnimation(rm ? M.short : M.pill) { completed = false }; return }
        cancel()
    }

    private func cancel() {
        guard holding else { return }
        task?.cancel()
        withAnimation(M.snappy) { progress = 0 }                                    // fill springs back
        withAnimation(rm ? M.short : M.pill) { holding = false; stage = 0 }        // label + width spring back
    }
}

// MARK: Thermal-dial wash behind the home content

enum Ramp {
    // Thermal palette (Ethan's dial, 2026-12-11): cold blue -> cyan -> amber -> orange -> warning red, no green.
    // Positions are ruler fractions (0 = 1 min, 1 = 24 h); deep/mid/light are the dial's c1/c2/c3.
    private static let stops: [(f: Double, deep: Color, mid: Color, light: Color)] = [
        (0,     Color(hex: 0x1D4ED8), Color(hex: 0x3B82F6), Color(hex: 0xBFDBFE)),
        (0.215, Color(hex: 0x0E7490), Color(hex: 0x22D3EE), Color(hex: 0xA5F3FC)),
        (0.392, Color(hex: 0xC2410C), Color(hex: 0xF59E0B), Color(hex: 0xFDE68A)),
        (0.595, Color(hex: 0xE01E0B), Color(hex: 0xFF6410), Color(hex: 0xFFC24A)),
        (1,     Color(hex: 0xB3071F), Color(hex: 0xFF3D1A), Color(hex: 0xFFB347)),
    ]
    static func at(_ f: Double) -> (deep: Color, mid: Color, light: Color) {
        let f = min(max(f, 0), 1)
        let i = stops.lastIndex { $0.f <= f } ?? 0
        let a = stops[i], b = stops[min(i + 1, stops.count - 1)]
        let t = b.f > a.f ? (f - a.f) / (b.f - a.f) : 0
        return (a.deep.mix(with: b.deep, by: t), a.mid.mix(with: b.mid, by: t), a.light.mix(with: b.light, by: t))
    }
    /// Ruler fraction for a number of minutes, interpolated between duration stops.
    static func fraction(minutes m: Double) -> Double {
        let s = Duration.stops, n = Double(s.count - 1)
        guard m > Double(s[0]) else { return 0 }
        guard let i = s.lastIndex(where: { Double($0) <= m }), i < s.count - 1 else { return 1 }
        return (Double(i) + (m - Double(s[i])) / Double(s[i + 1] - s[i])) / n
    }
}

struct Wash: View, Animatable {
    var f: Double      // slider fraction, springs with overshoot
    var intro: Double  // 0...1 fade-in
    var breathing: Bool
    var animatableData: AnimatablePair<Double, Double> {
        get { .init(f, intro) }
        set { f = newValue.first; intro = newValue.second }
    }
    var body: some View {
        let c = Ramp.at(f)
        TimelineView(.animation(paused: !breathing)) { ctx in
            let b = breathing ? 1 + sin(ctx.date.timeIntervalSinceReferenceDate * 0.5) * 0.015 : 1
            LinearGradient(colors: [c.deep, c.mid, c.light, .clear], startPoint: .bottom, endPoint: .top)
                .blur(radius: 36)
                // max ~0.85 of the window: the wash fades out before the title-bar strip (at 1.05 it hit that edge)
                .scaleEffect(y: (0.5 + 0.35 * min(max(f, 0), 1.2)) * b, anchor: .bottom)
                // ponytail: cap 0.95 -> 0.5 and fade the bottom 28% so footer text keeps its contrast (not measured)
                .opacity((0.4 + 0.55 * min(max(f, 0), 1)) * 0.5 * intro)
                .mask(LinearGradient(stops: [.init(color: .black.opacity(0.15), location: 0), .init(color: .black, location: 0.28), .init(color: .black, location: 1)],
                                     startPoint: .bottom, endPoint: .top))
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}
