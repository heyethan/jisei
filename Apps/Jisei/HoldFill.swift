import SwiftUI

/// Hold-fill colour drift: rose -> red -> crimson -> deep oxblood. Sets the overall hue of the fill as the hold advances.
enum Spectrum {
    private static let stops: [(f: Double, c: Color)] = [(0, Color(hex: 0xE11D48)), (0.35, Color(hex: 0xDC2626)), (0.7, Color(hex: 0xB91C1C)), (1, Color(hex: 0x7F1D1D))]
    static func at(_ f: Double) -> Color {
        let f = min(max(f, 0), 1)
        let i = stops.lastIndex { $0.f <= f } ?? 0
        let a = stops[i], b = stops[min(i + 1, stops.count - 1)]
        return a.c.mix(with: b.c, by: b.f > a.f ? (f - a.f) / (b.f - a.f) : 0)
    }
    /// One seamless flow cycle: rose, red, crimson, red-orange, back to rose.
    static let cycle: [Color] = [0xFB7185, 0xEF4444, 0xB91C1C, 0xF97316, 0xFB7185].map { Color(hex: $0) }
}

/// The progress fill: a gradient that streams toward the leading edge, a plusLighter glow copy and a feathered bright front.
/// Everything is composited, then clipped to the capsule LAST, so no colour (blur, glow) can render outside the pill.
struct HoldFill: View {
    var progress: CGFloat
    var flows: Bool
    static let cycleLength: CGFloat = 120, seconds = 1.4

    var body: some View {
        let p = Double(progress)
        let tone = Spectrum.at(p)
        // hue deepens over the hold: rose-weighted at the start, crimson-weighted at the end
        let cols = Spectrum.cycle.map { $0.mix(with: .black, by: 0.4).mix(with: tone, by: 0.3 + 0.5 * p) }
        let grad = LinearGradient(colors: cols + cols.dropFirst() + cols.dropFirst(), startPoint: .leading, endPoint: .trailing)
        GeometryReader { g in
            let x = g.size.width * progress, L = Self.cycleLength
            TimelineView(.animation(paused: !flows || progress <= 0)) { ctx in
                let ph = flows ? (ctx.date.timeIntervalSinceReferenceDate / Self.seconds).truncatingRemainder(dividingBy: 1) : 0
                let stream = grad.frame(width: 3 * L).offset(x: -L + CGFloat(ph) * L)   // moves right, toward the front
                ZStack(alignment: .leading) {
                    stream
                    stream.blur(radius: 6).blendMode(.plusLighter).opacity(0.4)            // glow
                }
                .frame(width: g.size.width, height: g.size.height, alignment: .leading)
                .mask(alignment: .leading) { Rectangle().frame(width: x) }
                .overlay(alignment: .leading) {                                               // feathered, brighter front
                    Rectangle().fill(Color(hex: 0xFB7185).mix(with: tone, by: 0.2)).frame(width: 20).blur(radius: 7).offset(x: x - 14)
                        .opacity(progress > 0.001 ? 1 : 0)
                }
            }
        }
        .compositingGroup()
        .clipShape(Capsule())
    }
}
