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
    /// Violet at the end of both the hold-to-start fill and the duration ramp. Red stays reserved for Emergency Exit.
    static let hold = Color(red: 0.49, green: 0.30, blue: 0.95)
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
    var prominent = false, circle = false
    var tint: Color = .accentColor
    var morph: (String, Namespace.ID)?
    func makeBody(configuration: Configuration) -> some View { GlassBody(configuration: configuration, s: self) }

    struct GlassBody: View {
        let configuration: Configuration
        let s: GlassButtonStyle
        @Environment(\.controlSize) private var size
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var rm
        var body: some View {
            let big = size == .large || size == .extraLarge
            let pressed = configuration.isPressed
            configuration.label
                .foregroundStyle(s.prominent ? Color.white : Color.primary)
                .padding(.horizontal, s.circle ? 10 : (big ? 16 : 12)).padding(.vertical, s.circle ? 10 : (big ? 8 : 5))
                .glass(s.prominent ? s.tint : nil, circle: s.circle, morph: s.morph)
                .contentShape(s.circle ? AnyShape(Circle()) : AnyShape(Capsule()))
                .scaleEffect(pressed && !rm ? 0.92 : 1)
                .animation(rm ? nil : (pressed ? M.press : M.release), value: pressed)
                .opacity(enabled ? 1 : 0.45)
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
    @ViewBuilder var label: Label
    var animatableData: CGFloat { get { progress } set { progress = newValue } }
    var body: some View {
        let tint = Color.blue.mix(with: .hold, by: progress)
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Color.clear
                Rectangle().fill(Color.hold.opacity(0.55)).frame(width: g.size.width * progress)   // left-to-right sweep
            }
        }
        .clipShape(Capsule())
        // the label lives INSIDE the glass: as a sibling the tinted glass washed it out (blue on blue)
        .overlay { label }
        .glass(tint, morph: ("primary", ns))
    }
}

struct HoldPill: View {
    let ns: Namespace.ID
    @Binding var progress: CGFloat
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var rm
    @Environment(\.isEnabled) private var enabled
    @State private var holding = false
    @State private var completed = false
    @State private var dragCancelled = false
    @State private var formed = false
    @State private var labelShown = false
    @State private var breathe = 0
    @State private var task: Task<Void, Never>?
    @State private var tracker = JellyTracker()
    @FocusState private var focused: Bool

    var body: some View {
        let amp: Double = rm ? 0 : 1
        HoldSurface(progress: progress, ns: ns) {
            Text(holding ? "Keep holding…" : "Hold to Start").font(.title3.weight(.semibold)).foregroundStyle(.white)
                .contentTransition(.opacity).animation(M.short, value: holding)
                .opacity(labelShown ? 1 : 0).animation(rm ? M.short : M.ease(0.22), value: labelShown)
                .scaleEffect(labelShown || rm ? 1 : 0.4).animation(M.soft, value: labelShown)
        }
        // own focus ring: the system one is laid out at the pill's 16 pt pre-formed size and never follows it
        // shown only for keyboard navigation, like system focus rings (not on every launch)
        .overlay(Capsule().strokeBorder(Color.accentColor, lineWidth: 2).padding(-4)
            .opacity(focused && NSApplication.shared.isFullKeyboardAccessEnabled ? 1 : 0))
        .modifier(Jelly(width: formed ? 200 : 16, height: formed ? 52 : 16, tracker: tracker, enabled: !rm))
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
        .accessibilityAction { breathe += 1; model.start() }   // assistive tech cannot hold
        .onAppear {
            if rm { formed = true; withAnimation(M.short) { labelShown = true }; return }
            withAnimation(M.drop) { formed = true }
            Task { try? await Task.sleep(for: .seconds(0.2)); labelShown = true }
        }
    }

    private func haptic(_ p: NSHapticFeedbackManager.FeedbackPattern) {
        NSHapticFeedbackManager.defaultPerformer.perform(p, performanceTime: .now)
    }

    private func begin() {
        guard enabled, !holding, !completed else { return }
        holding = true
        withAnimation(.linear(duration: 1.5)) { progress = 1 }
        task = Task {
            for i in 1...5 {
                try? await Task.sleep(for: .seconds(0.3))
                guard !Task.isCancelled else { return }
                if i < 5 { haptic(.levelChange) } else { await finish() }
            }
        }
    }

    private func finish() async {
        completed = true; holding = false
        haptic(.generic); breathe += 1
        try? await Task.sleep(for: .seconds(0.3))
        model.start()
        try? await Task.sleep(for: .seconds(0.5))
        withAnimation(M.snappy) { progress = 0 }
    }

    private func end() {
        if completed { completed = false; return }
        cancel()
    }

    private func cancel() {
        guard holding else { return }
        task?.cancel(); holding = false
        withAnimation(M.snappy) { progress = 0 }
    }
}

// MARK: Thermal-dial wash behind the home content

enum Ramp {
    // (position, deep, light); mid is their average. Calm commitment ramp ending on the hold violet.
    private static let stops: [(f: Double, deep: Color, light: Color)] = [
        (0, Color(hex: 0x0E7490), Color(hex: 0x22D3EE)),
        (0.35, Color(hex: 0x1D4ED8), Color(hex: 0x3B82F6)),
        (0.7, Color(hex: 0x4338CA), Color(hex: 0x6366F1)),
        (1, Color(hex: 0x6D28D9), Color(hex: 0x8B5CF6)),
    ]
    static func at(_ f: Double) -> (deep: Color, mid: Color, light: Color) {
        let f = min(max(f, 0), 1)
        let i = stops.lastIndex { $0.f <= f } ?? 0
        let a = stops[i], b = stops[min(i + 1, stops.count - 1)]
        let t = b.f > a.f ? (f - a.f) / (b.f - a.f) : 0
        let deep = a.deep.mix(with: b.deep, by: t), light = a.light.mix(with: b.light, by: t)
        return (deep, deep.mix(with: light, by: 0.5), light)
    }
}

struct Wash: View, Animatable {
    var f: Double      // slider fraction, springs with overshoot
    var hold: Double   // hold-to-start progress: colour blends toward the hold violet
    var intro: Double  // 0...1 fade-in
    var breathing: Bool
    var animatableData: AnimatablePair<Double, AnimatablePair<Double, Double>> {
        get { .init(f, .init(hold, intro)) }
        set { f = newValue.first; hold = newValue.second.first; intro = newValue.second.second }
    }
    var body: some View {
        let c = Ramp.at(f)
        let k = hold * 0.8
        let deep = c.deep.mix(with: .hold, by: k), mid = c.mid.mix(with: .hold, by: k), light = c.light.mix(with: .hold, by: k)
        TimelineView(.animation(paused: !breathing)) { ctx in
            let b = breathing ? 1 + sin(ctx.date.timeIntervalSinceReferenceDate * 0.5) * 0.015 : 1
            LinearGradient(colors: [deep, mid, light, .clear], startPoint: .bottom, endPoint: .top)
                .blur(radius: 36)
                // max ~0.85 of the window: the wash fades out before the title-bar strip (at 1.05 it hit that edge)
                .scaleEffect(y: (0.5 + 0.35 * min(max(f, 0), 1.2)) * b, anchor: .bottom)
                // ponytail: cap 0.95 -> 0.6 and fade the bottom 28% so footer text keeps its contrast (not measured)
                .opacity((0.4 + 0.55 * min(max(f, 0), 1)) * 0.6 * intro)
                .mask(LinearGradient(stops: [.init(color: .black.opacity(0.15), location: 0), .init(color: .black, location: 0.28), .init(color: .black, location: 1)],
                                     startPoint: .bottom, endPoint: .top))
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}
