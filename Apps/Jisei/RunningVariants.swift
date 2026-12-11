import SwiftUI
import JiseiClient
import JiseiShared

// Design variants of the running screen, behind JISEI_RUNNING_VARIANT=a|b|c|w (unset = the classic screen in Views.swift).

enum RunningVariant: String {
    case a, b, c, w
    static let current: RunningVariant? = ProcessInfo.processInfo.environment["JISEI_RUNNING_VARIANT"].flatMap(RunningVariant.init(rawValue:))

    /// Content height; the window adds the 32 pt title bar on top (window = this + 32).
    var height: CGFloat {
        switch self { case .a: 378; case .b: 290; case .c: 410; case .w: 356 }
    }

    @ViewBuilder func screen(ns: Namespace.ID) -> some View {
        switch self {
        case .a: RingScreen(ns: ns)
        case .b: HorizonScreen(ns: ns)
        case .c: LedgerScreen(ns: ns)
        case .w: HeldScreen(ns: ns)
        }
    }
}

private let inset: CGFloat = 24          // = Views.swift margin
private let titleBar: CGFloat = 32

// MARK: shared pieces

private let roseHex: UInt32 = 0xFB7185, oxbloodHex: UInt32 = 0x7F1D1D
private let redRamp = [Color(hex: 0xFB7185), Color(hex: 0xE11D48), Color(hex: 0xDC2626), Color(hex: 0xB91C1C), Color(hex: 0x7F1D1D)]

extension AppModel {
    /// Share of the block still to run, 0...1.
    var left: Double { blockTotal > 0 ? min(max(remaining / blockTotal, 0), 1) : 1 }
    fileprivate var startedAt: Date? { endsAt.flatMap { e in blockTotal > 0 ? e.addingTimeInterval(-blockTotal) : nil } }
    var siteCount: String { let n = entries.count; return mode == .allowlist ? "\(n) allowed" : n == 0 ? "No sites" : "\(n) site\(n == 1 ? "" : "s")" }
}

/// Screen frame: content under the title bar, pinned to the 24 pt left/right/bottom inset.
private struct Frame<Content: View>: View {
    var top: CGFloat = 12
    var alignment: HorizontalAlignment = .center
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: alignment, spacing: 0) { content }
            .padding(.top, titleBar + top).padding([.horizontal, .bottom], inset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .ignoresSafeArea(.container, edges: .top)
    }
}

private struct Clock: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var rm
    var size: CGFloat
    var design: Font.Design = .default
    var weight: Font.Weight = .thin
    var body: some View {
        Text(Duration.clock(model.remaining))
            .font(.system(size: size, weight: weight, design: design).monospacedDigit())
            .contentTransition(.numericText(countsDown: true))
            .animation(rm ? nil : .snappy, value: Int(model.remaining.rounded(.up)))
            .lineLimit(1).minimumScaleFactor(0.7)
            .accessibilityLabel("Time left \(Duration.label(minutes: max(1, Int(model.remaining / 60))))")
    }
}

private struct Extras: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        if !model.warnings.isEmpty { Text(model.warnings.joined(separator: " ")).font(.callout).foregroundStyle(.secondary) }
        Notes()
    }
}

private extension View {
    @ViewBuilder func glassIn<S: Shape>(_ shape: S, morph: (String, Namespace.ID)? = nil) -> some View {
        if #available(macOS 26, *) {
            if let morph { glassEffect(.regular, in: shape).glassEffectID(morph.0, in: morph.1) } else { glassEffect(.regular, in: shape) }
        } else { background(.thinMaterial, in: shape) }
    }
}

/// One half of a split glass capsule: tactile press, faint hover wash, optional morph id.
private struct HalfStyle: ButtonStyle {
    let shape: UnevenRoundedRectangle
    var morph: (String, Namespace.ID)?
    func makeBody(configuration: Configuration) -> some View { Inner(configuration: configuration, s: self) }
    struct Inner: View {
        let configuration: Configuration
        let s: HalfStyle
        @Environment(\.accessibilityReduceMotion) private var rm
        @State private var hover = false
        var body: some View {
            let pressed = configuration.isPressed
            configuration.label
                .frame(maxWidth: .infinity, minHeight: 44)
                .glassIn(s.shape, morph: s.morph)
                .overlay(s.shape.fill(Color.primary.opacity(hover && !pressed ? 0.09 : 0)).allowsHitTesting(false))
                .contentShape(s.shape)
                .onHover { hover = $0 }
                .scaleEffect(pressed && !rm ? 0.96 : 1)
                .animation(rm ? nil : (pressed ? M.press : M.release), value: pressed)
                .animation(rm ? nil : M.snappy, value: hover)
        }
    }
}

struct Disc: View {
    let text: String
    var size: CGFloat = 26
    var body: some View {
        Text(text).font(.system(size: size * 0.43, weight: .semibold)).foregroundStyle(.white)
            .frame(minWidth: size, minHeight: size).padding(.horizontal, text.count > 1 ? 4 : 0)
            .background(Capsule().fill(Color.monogram))
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.16), lineWidth: 1))
            .accessibilityHidden(true)
    }
}

// MARK: A "Ring"

private struct RingScreen: View {
    let ns: Namespace.ID
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var rm

    var body: some View {
        let d: CGFloat = 200, line: CGFloat = 13
        Frame(top: 8) {
            ZStack {
                Circle().stroke(Color.primary.opacity(0.09), lineWidth: line)
                Circle().trim(from: 1 - model.left, to: 1)
                    .stroke(AngularGradient(gradient: Gradient(colors: redRamp), center: .center, startAngle: .degrees(360 * (1 - model.left)), endAngle: .degrees(360)), style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .shadow(color: Color(hex: 0xE11D48).opacity(0.35), radius: 10)
                    .animation(rm ? nil : .linear(duration: 1), value: model.left)
                VStack(spacing: 2) {
                    Clock(size: 42)
                    if let end = model.endsAt { Text("ends \(endsText(end))").font(.callout).foregroundStyle(Color.quiet) }
                }
                .padding(.horizontal, line + 4)
            }
            .frame(width: d, height: d).padding(line / 2)
            .reveal(0.04)

            HStack(spacing: 2) {
                Button { model.push(.add) } label: { Label("Add to Blocklist", systemImage: "plus") }
                    .buttonStyle(HalfStyle(shape: .init(topLeadingRadius: 22, bottomLeadingRadius: 22, bottomTrailingRadius: 6, topTrailingRadius: 6), morph: ("primary", ns)))
                    .focusEffectDisabled().reveal(0.12, x: -12)
                Button { model.push(.extend) } label: { Label("Extend Block Timer", systemImage: "clock.arrow.circlepath") }
                    .buttonStyle(HalfStyle(shape: .init(topLeadingRadius: 6, bottomLeadingRadius: 6, bottomTrailingRadius: 22, topTrailingRadius: 22), morph: ("extend", ns)))
                    .focusEffectDisabled().reveal(0.18, x: 12)
            }
            .padding(.top, 14)

            Spacer(minLength: 12)
            Extras()
            HStack(spacing: 10) {
                let shown = Array(model.entries.prefix(4)), extra = model.entries.count - shown.count
                HStack(spacing: -9) {
                    ForEach(Array(shown.enumerated()), id: \.offset) { _, e in Disc(text: monogram(e)) }
                    if extra > 0 { Disc(text: "+\(extra)") }
                }
                Text(model.siteCount).foregroundStyle(Color.quiet).lineLimit(1)
                Spacer(minLength: 8)
                Button("View Blocklist") { model.push(.blocklist) }.secondaryButton().controlSize(.large)
            }
            .reveal(0.24)
        }
    }
}

// MARK: B "Horizon"

private struct HorizonScreen: View {
    let ns: Namespace.ID
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var rm
    @State private var intro = 0.0

    var body: some View {
        Frame(top: 14, alignment: .leading) {
            Text(model.endsAt.map { "BLOCKING UNTIL \(endsText($0).uppercased())" } ?? "BLOCKING")
                .font(.caption.weight(.semibold)).tracking(1.4).foregroundStyle(Color.quiet).reveal(0.04, x: -12)
            Clock(size: 80).padding(.top, 2).padding(.leading, -3).reveal(0.08, x: -12)
            Spacer(minLength: 12)
            Extras()
            HStack(spacing: 12) {
                Text(model.entries.isEmpty ? model.siteCount : "\(model.siteCount) · \(model.entries[0])\(model.entries.count > 1 ? "…" : "")")
                    .foregroundStyle(Color.quiet).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 8)
                Button("View Blocklist") { model.push(.blocklist) }.secondaryButton(compact: false)
            }
            .padding(.bottom, 14).reveal(0.14)
            HStack(spacing: 12) {
                Button { model.push(.add) } label: { Text("Add to Blocklist").frame(maxWidth: .infinity) }
                    .secondaryButton(morph: ("primary", ns)).reveal(0.18, x: -12)
                Button { model.push(.extend) } label: { Text("Extend Block Timer").frame(maxWidth: .infinity) }
                    .secondaryButton(morph: ("extend", ns)).reveal(0.24, x: 12)
            }
            .controlSize(.large)
        }
        .background(alignment: .bottom) {
            GeometryReader { g in
                LinearGradient(colors: [Color(hex: 0xFB7185).opacity(0.0), Color(hex: 0xE11D48).opacity(0.5), Color(hex: 0xB91C1C).opacity(0.7), Color(hex: oxbloodHex).opacity(0.85)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: g.size.height * model.left * intro).frame(maxHeight: .infinity, alignment: .bottom)
                    .animation(rm ? nil : .linear(duration: 1), value: model.left)
            }
            .ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
        }
        .onAppear { withAnimation(rm ? M.short : M.dial.delay(0.1)) { intro = 1 } }
    }
}

// MARK: C "Ledger"

private struct Ticks: View {
    let elapsed: Double
    var body: some View {
        Canvas { ctx, size in
            let n = 48, pitch = size.width / CGFloat(n), cur = min(n - 1, Int(elapsed * Double(n)))
            for i in 0..<n {
                let h: CGFloat = i == cur ? size.height : (i % 4 == 0 ? size.height * 0.68 : size.height * 0.44)
                let r = CGRect(x: pitch * (CGFloat(i) + 0.5) - 1.25, y: size.height - h, width: 2.5, height: h)
                let t = Double(i - cur) / Double(max(1, n - 1 - cur))
                let c = i < cur ? Color.primary.opacity(0.16) : Color(hex: roseHex).mix(with: Color(hex: oxbloodHex), by: t)
                ctx.fill(Path(roundedRect: r, cornerRadius: 1.25), with: .color(c))
            }
        }
        .accessibilityHidden(true)
    }
}

private struct LedgerScreen: View {
    let ns: Namespace.ID
    @Environment(AppModel.self) private var model

    var body: some View {
        Frame(top: 8, alignment: .leading) {
            HStack(alignment: .center, spacing: 12) {
                Clock(size: 42)
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 3) {
                    if let end = model.endsAt { fact("ends", endsText(end)) }
                    if let s = model.startedAt { fact("started", endsText(s)) }
                    fact("blocking", model.siteCount)
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 20)
            .frame(maxWidth: .infinity).panel().reveal(0.04)

            Ticks(elapsed: 1 - model.left).frame(height: 30).padding(.top, 20).reveal(0.1)

            HStack {
                Text("BLOCKED NOW").font(.caption.weight(.semibold)).tracking(1.2).foregroundStyle(Color.quiet)
                Spacer()
                Button("View all \(model.entries.count)") { model.push(.blocklist) }
                    .secondaryButton(compact: true).accessibilityLabel("View Blocklist")
            }
            .padding(.top, 24).reveal(0.14)
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(model.entries.prefix(3).enumerated()), id: \.offset) { i, e in
                    HStack(spacing: 10) { Disc(text: monogram(e), size: 24); Text(e).lineLimit(1); Spacer() }.reveal(0.16 + 0.04 * Double(i), x: -12)
                }
            }
            .padding(.top, 14)

            Spacer(minLength: 12)
            Extras()
            HStack(spacing: 12) {
                Spacer()
                Button { model.push(.add) } label: { Label("Add to Blocklist", systemImage: "plus").fixedSize() }
                    .secondaryButton(morph: ("primary", ns)).reveal(0.26, x: -12)
                Button { model.push(.extend) } label: { Label("Extend Block Timer", systemImage: "clock.arrow.circlepath").fixedSize() }
                    .secondaryButton(morph: ("extend", ns)).reveal(0.3, x: 12)
            }
            .controlSize(.large)
        }
    }

    private func fact(_ k: String, _ v: String) -> some View {
        HStack(spacing: 6) {
            Text(k).font(.caption).foregroundStyle(.secondary).frame(width: 46, alignment: .trailing)
            Text(v).font(.callout).monospacedDigit().foregroundStyle(Color.quiet).lineLimit(1).fixedSize()
        }
    }
}

// MARK: W "Held" (the brand mark is the timer)

/// The Jisei self-hold mark on the 100-unit grid, cropped to "12 8 76 84" (build.py in jisei-design/brand-final).
struct Mark: Shape {
    enum Part { case head, arms }
    let part: Part
    func path(in rect: CGRect) -> Path {
        let s = rect.height / 84
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + (x - 12) * s, y: rect.minY + (y - 8) * s) }
        func arm(_ a: CGPoint, _ b: CGPoint, width: CGFloat, cap: CGLineCap) -> Path {
            Path { $0.move(to: a); $0.addLine(to: b) }.strokedPath(StrokeStyle(lineWidth: width * s, lineCap: cap))
        }
        switch part {
        case .head: return Path(ellipseIn: CGRect(x: pt(50 - 11.5, 25 - 11.5).x, y: pt(50 - 11.5, 25 - 11.5).y, width: 23 * s, height: 23 * s))
        case .arms:
            let over = arm(pt(75, 47), pt(28, 80), width: 16, cap: .round)
            let gap = arm(pt(75, 47), pt(28, 80), width: 24, cap: .butt)   // 4-unit clear band beside the over arm
            let under = arm(pt(25, 47), pt(72, 80), width: 16, cap: .round).subtracting(gap)
            return under.union(over)
        }
    }
}

private struct HeldScreen: View {
    let ns: Namespace.ID
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var rm

    var body: some View {
        let h: CGFloat = 150, w = h * 76 / 84
        let top: CGFloat = 0.369, bottom: CGFloat = 0.952    // arms' vertical extent inside the crop
        let cut = bottom - (bottom - top) * model.left       // drains from the top
        Frame(top: 6) {
            ZStack {
                TimelineView(.animation(paused: rm)) { ctx in
                    let b = rm ? 0 : sin(ctx.date.timeIntervalSinceReferenceDate * 0.7)
                    Ellipse().fill(RadialGradient(colors: [Color(hex: 0xE11D48).opacity(0.4), .clear], center: .center, startRadius: 0, endRadius: 80))
                        .frame(width: 190, height: 100).blur(radius: 12)
                        .opacity(0.65 + 0.2 * b).scaleEffect(1 + 0.05 * b).offset(y: 42)
                }
                Mark(part: .arms).fill(Color.primary.opacity(0.2)).frame(width: w, height: h)
                Mark(part: .arms)
                    .fill(LinearGradient(stops: [.init(color: Color(hex: 0xFDA4AF), location: 0), .init(color: Color(hex: 0xE11D48), location: 0.35),
                                                 .init(color: Color(hex: 0xB91C1C), location: 0.75), .init(color: Color(hex: oxbloodHex), location: 1)],
                                         startPoint: UnitPoint(x: 8 / 76, y: 7 / 84), endPoint: UnitPoint(x: 58 / 76, y: 1)))
                    .frame(width: w, height: h)
                    .mask(alignment: .bottom) { Rectangle().frame(width: w, height: h * (1 - cut)) .frame(width: w, height: h, alignment: .bottom) }
                    .animation(rm ? nil : .linear(duration: 1), value: model.left)
                Mark(part: .head).fill(Color.ink).frame(width: w, height: h)
            }
            .frame(width: 240, height: h).accessibilityHidden(true).reveal(0.04)

            Clock(size: 46, design: .rounded, weight: .light).padding(.top, 10).reveal(0.1)
            if let end = model.endsAt { Text("ends \(endsText(end))").foregroundStyle(Color.quiet).padding(.top, 1).reveal(0.14) }

            Spacer(minLength: 10)
            Extras()
            HStack(spacing: 14) {
                Button { model.push(.add) } label: { Image(systemName: "plus").font(.system(size: 17, weight: .medium)).frame(width: 22, height: 22) }
                    .secondaryButton(circle: true, morph: ("primary", ns)).help("Add to Blocklist").accessibilityLabel("Add to Blocklist").reveal(0.18, x: -12)
                Button { model.push(.extend) } label: { Image(systemName: "clock.arrow.circlepath").font(.system(size: 17, weight: .medium)).frame(width: 22, height: 22) }
                    .secondaryButton(circle: true, morph: ("extend", ns)).help("Extend Block Timer").accessibilityLabel("Extend Block Timer").reveal(0.22)
                Button { model.push(.blocklist) } label: { Image(systemName: "list.bullet").font(.system(size: 17, weight: .medium)).frame(width: 22, height: 22) }
                    .secondaryButton(circle: true).help("View Blocklist").accessibilityLabel("View Blocklist").reveal(0.26, x: 12)
            }
            Text(model.summary).font(.callout).foregroundStyle(Color.quiet).lineLimit(1).truncationMode(.tail).padding(.top, 12).reveal(0.3)
        }
    }
}

// MARK: shared pieces used by the default screens (Ethan's picks 2026-12-10)

/// First four sites as overlapping monogram discs, then "+N".
struct MonogramStack: View {
    let entries: [String]
    var body: some View {
        let shown = Array(entries.prefix(4)), extra = entries.count - shown.count
        HStack(spacing: -9) {
            ForEach(Array(shown.enumerated()), id: \.offset) { _, e in Disc(text: monogram(e)) }
            if extra > 0 { Disc(text: "+\(extra)") }
        }
        .accessibilityHidden(true)
    }
}

/// The self-hold figure as the timer: red arms drain from the top as the block runs; a faint ghost keeps the shape.
struct HeldFigure: View {
    let left: Double
    var height: CGFloat = 150
    @Environment(\.accessibilityReduceMotion) private var rm
    var body: some View {
        let h = height, w = h * 76 / 84
        let top: CGFloat = 0.369, bottom: CGFloat = 0.952    // arms' vertical extent inside the crop
        let cut = bottom - (bottom - top) * left
        ZStack {
            TimelineView(.animation(paused: rm)) { ctx in
                let b = rm ? 0 : sin(ctx.date.timeIntervalSinceReferenceDate * 0.7)
                Ellipse().fill(RadialGradient(colors: [Color(hex: 0xE11D48).opacity(0.32), .clear], center: .center, startRadius: 0, endRadius: h * 0.53))
                    .frame(width: h * 1.27, height: h * 0.66).blur(radius: 12)
                    .opacity(0.6 + 0.2 * b).scaleEffect(1 + 0.05 * b).offset(y: h * 0.28)
            }
            Mark(part: .arms).fill(Color.primary.opacity(0.12)).frame(width: w, height: h)
            Mark(part: .arms)
                .fill(LinearGradient(stops: [.init(color: Color(hex: 0xFDA4AF), location: 0), .init(color: Color(hex: 0xE11D48), location: 0.35),
                                             .init(color: Color(hex: 0xB91C1C), location: 0.75), .init(color: Color(hex: 0x7F1D1D), location: 1)],
                                     startPoint: UnitPoint(x: 8 / 76, y: 7 / 84), endPoint: UnitPoint(x: 58 / 76, y: 1)))
                .frame(width: w, height: h)
                .mask(alignment: .bottom) { Rectangle().frame(width: w, height: h * (1 - cut)).frame(width: w, height: h, alignment: .bottom) }
                .animation(rm ? nil : .linear(duration: 1), value: left)
            Mark(part: .head).fill(Color.ink).frame(width: w, height: h)
        }
        .frame(width: w, height: h)
        .accessibilityHidden(true)
    }
}

/// Window-filling red wash from the bottom; its height follows the share of the block still to run.
struct RedWash: View {
    let left: Double
    @Environment(\.accessibilityReduceMotion) private var rm
    @State private var intro = 0.0
    var body: some View {
        GeometryReader { g in
            LinearGradient(colors: [Color(hex: 0xFB7185).opacity(0), Color(hex: 0xE11D48).opacity(0.4), Color(hex: 0xB91C1C).opacity(0.6), Color(hex: 0x7F1D1D).opacity(0.8)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: g.size.height * 0.75 * left * intro).frame(maxHeight: .infinity, alignment: .bottom)
                .animation(rm ? nil : .linear(duration: 1), value: left)
        }
        .allowsHitTesting(false).accessibilityHidden(true)
        .onAppear { withAnimation(rm ? M.short : M.dial.delay(0.1)) { intro = 1 } }
    }
}

/// Duration control: one tick per duration stop; ticks up to the choice light along the red ramp. Drag or click.
struct TickRuler: View {
    @Binding var index: Double
    let count: Int
    @Environment(\.accessibilityReduceMotion) private var rm
    var body: some View {
        let sel = Int(index.rounded())
        GeometryReader { g in
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(0..<count, id: \.self) { i in
                    let f = Double(i) / Double(max(1, count - 1)), on = i <= sel, cur = i == sel
                    Capsule()
                        .fill(on ? Ramp.at(f).mid : Color.primary.opacity(0.18))
                        .frame(width: cur ? 3 : 2, height: cur ? 30 : (i % 4 == 0 ? 18 : 11))
                        .shadow(color: cur ? Ramp.at(f).mid.opacity(0.7) : .clear, radius: 6)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .animation(rm ? nil : M.snappy.delay(Double(abs(i - sel)) * 0.004), value: sel)
                }
            }
            .frame(height: 30, alignment: .bottom)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                let x = min(max(v.location.x / max(1, g.size.width), 0), 1)
                let new = (x * Double(count - 1)).rounded()
                if new != index { index = new }
            })
        }
        .frame(height: 30)
        .accessibilityRepresentation {
            Slider(value: $index, in: 0...Double(count - 1), step: 1).accessibilityLabel("Block duration")
        }
    }
}
