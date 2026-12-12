import SwiftUI
import JiseiShared

// Pieces of the running and home screens (Ethan's picks 2026-12-10, from the A/B/C/W design round):
// the self-hold figure timer, the draining red wash, the tick ruler and the monogram stack.

extension AppModel {
    /// Share of the block still to run, 0...1.
    /// Ramp position of the time left: the block cools toward blue as it ends.
    var heat: Double { Ramp.fraction(minutes: remaining / 60) }
    var left: Double { blockTotal > 0 ? min(max(remaining / blockTotal, 0), 1) : 1 }
    var siteCount: String { let n = shownCount, f = n.formatted(); return mode == .allowlist ? "\(f) allowed" : n == 0 ? "No sites" : "\(f) site\(n == 1 ? "" : "s")" }
}


/// A monogram letter, or an SF Symbol when the letter would mean nothing (punycode, IP literals).
struct MonogramFace: View {
    let text: String
    var symbol: String?
    var body: some View { if let symbol { Image(systemName: symbol) } else { Text(text) } }
}

/// "9k" for counts that would not fit a disc (floor, so the badge never overstates); exact below 1,000.
func compactCount(_ n: Int) -> String { n < 1000 ? "\(n)" : "\(n / 1000)k" }

/// Monogram disc (letter, symbol or "+N").
struct Disc: View {
    let text: String
    var symbol: String?
    var size: CGFloat = 26
    var body: some View {
        MonogramFace(text: text, symbol: symbol).font(.system(size: size * 0.43, weight: .semibold)).foregroundStyle(.white)
            .lineLimit(1).minimumScaleFactor(0.5).padding(.horizontal, 2)
            .frame(width: size, height: size)   // always a circle; "+999" / "+9k" scale down to fit
            .background(Circle().fill(Color.monogram))
            .overlay(Circle().strokeBorder(Color.primary.opacity(0.16), lineWidth: 1))
            .accessibilityHidden(true)
    }
}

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

// MARK: shared pieces used by the default screens (Ethan's picks 2026-12-10)

/// First four sites as overlapping monogram discs, then "+N".
struct MonogramStack: View {
    let entries: [String]
    var total: Int? = nil   // true count when `entries` is capped
    var body: some View {
        let shown = Array(entries.prefix(4)), extra = (total ?? entries.count) - shown.count
        HStack(spacing: -9) {
            ForEach(Array(shown.enumerated()), id: \.offset) { _, e in Disc(text: monogram(e), symbol: monogramSymbol(e)) }
            if extra > 0 { Disc(text: "+\(compactCount(extra))") }
        }
        .accessibilityHidden(true)
    }
}

/// The self-hold figure as the timer: red arms drain from the top as the block runs; a faint ghost keeps the shape.
struct HeldFigure: View {
    let left: Double
    var heat: Double = 1
    var height: CGFloat = 150
    @Environment(\.accessibilityReduceMotion) private var rm
    var body: some View {
        let h = height, w = h * 76 / 84
        let top: CGFloat = 0.369, bottom: CGFloat = 0.952    // arms' vertical extent inside the crop
        let cut = bottom - (bottom - top) * left
        ZStack {
            TimelineView(.animation(paused: rm)) { ctx in
                let b = rm ? 0 : sin(ctx.date.timeIntervalSinceReferenceDate * 0.7)
                Ellipse().fill(RadialGradient(colors: [Ramp.at(heat).mid.opacity(0.32), .clear], center: .center, startRadius: 0, endRadius: h * 0.53))
                    .frame(width: h * 1.27, height: h * 0.66).blur(radius: 12)
                    .opacity(0.6 + 0.2 * b).scaleEffect(1 + 0.05 * b).offset(y: h * 0.28)
            }
            Mark(part: .arms).fill(Color.primary.opacity(0.12)).frame(width: w, height: h)
            Mark(part: .arms)
                .fill(LinearGradient(stops: [.init(color: Ramp.at(heat).light, location: 0), .init(color: Ramp.at(heat).mid, location: 0.4),
                                             .init(color: Ramp.at(heat).deep, location: 1)],
                                     startPoint: UnitPoint(x: 8 / 76, y: 7 / 84), endPoint: UnitPoint(x: 58 / 76, y: 1)))
                .frame(width: w, height: h)
                .mask(alignment: .bottom) { Rectangle().frame(width: w, height: h * (1 - cut)).frame(width: w, height: h, alignment: .bottom) }
                .animation(rm ? nil : .linear(duration: 1), value: left)
                .animation(rm ? nil : .linear(duration: 1), value: heat)
            Mark(part: .head).fill(Color.ink).frame(width: w, height: h)
        }
        .frame(width: w, height: h)
        .accessibilityHidden(true)
    }
}

/// Window-filling red wash from the bottom; its height follows the share of the block still to run.
struct RedWash: View {
    let left: Double
    var heat: Double = 1
    @Environment(\.accessibilityReduceMotion) private var rm
    @State private var intro = 0.0
    var body: some View {
        GeometryReader { g in
            let c = Ramp.at(heat)
            LinearGradient(colors: [c.light.opacity(0), c.mid.opacity(0.4), c.deep.opacity(0.6), c.deep.opacity(0.8)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: g.size.height * 0.75 * left * intro).frame(maxHeight: .infinity, alignment: .bottom)
                .animation(rm ? nil : .linear(duration: 1), value: left)
                .animation(rm ? nil : .linear(duration: 1), value: heat)
        }
        .allowsHitTesting(false).accessibilityHidden(true)
        .onAppear { withAnimation(rm ? M.short : M.dial.delay(0.1)) { intro = 1 } }
    }
}

/// Duration control: one tick per duration stop. Lit ticks follow the thermal ramp by position, cold blue (short)
/// through cyan, amber and orange to warning red (24 h) (Ethan 2026-12-11). Drag or click.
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
