import SwiftUI
import WattsupCore

/// The battery as a level gauge: the fill is the charge, and a gentle surface moves while
/// power flows, faster the more watts move in or out.
struct BatteryTank: View {
    let snapshot: PowerSnapshot
    var width: CGFloat = 56
    var height: CGFloat = 92
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.windowIsOnScreen) private var onScreen
    @State private var clock = AnimationClock()
    @Environment(\.demoFrame) private var demoFrame

    private var level: Double { Double(snapshot.percent) / 100 }
    private var watts: Double { snapshot.batteryWatts }
    private var flowing: Bool { abs(watts) > 0.3 || snapshot.state == .charging }
    private var tint: Color {
        if snapshot.state == .discharging && snapshot.percent <= 15 { return Theme.warning }
        return watts < -0.05 ? Theme.draining : Theme.charging
    }

    var body: some View {
        VStack(spacing: 0) {
            // Terminal cap on top, like a battery standing upright
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(Color.primary.opacity(0.35))
                .frame(width: width * 0.36, height: height * 0.06)
            TimelineView(.animation(minimumInterval: 1 / 60, paused: reduceMotion || !flowing || !onScreen)) { context in
                Canvas { ctx, size in
                    clock.demo = demoFrame
                    clock.tick(context.date.timeIntervalSinceReferenceDate)
                    draw(in: &ctx, size: size)
                }
            }
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: width * 0.18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: width * 0.18, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.35), lineWidth: 2))
        }
        .accessibilityElement()
        .accessibilityLabel("Battery")
        .accessibilityValue("\(snapshot.percent) percent, \(snapshot.statusLine)")
    }

    private func draw(in ctx: inout GraphicsContext, size: CGSize) {
        ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color.primary.opacity(0.06)))

        // Speed follows the measured watts, so a fast charge visibly churns more
        let speed = min(3, 0.6 + abs(watts) / 20)
        // Accumulated, so the motion speeds up or slows down instead of jumping when watts change
        let wavePhase = clock.value("wave", speed: speed * 2, period: 2 * .pi)
        let amplitude = flowing ? max(1, size.height * 0.015) : 0.5
        let surface = size.height * (1 - level)

        var back = Path(), front = Path()
        for (path, phase, scale) in [(0, 0.0, 0.7), (1, 1.7, 1.0)] {
            var p = Path()
            p.move(to: CGPoint(x: 0, y: size.height))
            for x in stride(from: 0, through: size.width, by: 2) {
                let wave = sin((x / size.width) * .pi * 2 + wavePhase + phase)
                p.addLine(to: CGPoint(x: x, y: surface + wave * amplitude * scale))
            }
            p.addLine(to: CGPoint(x: size.width, y: size.height))
            p.closeSubpath()
            if path == 0 { back = p } else { front = p }
        }
        ctx.fill(back, with: .color(tint.opacity(0.35)))
        ctx.fill(front, with: .color(tint.opacity(0.85)))
        if snapshot.state == .charging { drawBolt(in: &ctx, size: size) }
    }

    /// The site's bolt, cut out of the liquid and gently glowing while the battery charges.
    private func drawBolt(in ctx: inout GraphicsContext, size: CGSize) {
        // Drawn on a 21 x 42 grid, centered a little below the middle of the tank
        let points: [CGPoint] = [.init(x: 15, y: 0), .init(x: 0, y: 24), .init(x: 10, y: 24), .init(x: 6, y: 42),
                                 .init(x: 21, y: 17), .init(x: 11, y: 17)]
        let scale = size.height * 0.36 / 42
        let origin = CGPoint(x: size.width / 2 - 10.5 * scale, y: size.height * 0.6 - 21 * scale)
        var bolt = Path()
        bolt.addLines(points.map { CGPoint(x: origin.x + $0.x * scale, y: origin.y + $0.y * scale) })
        bolt.closeSubpath()
        let glow = 0.65 + 0.2 * sin(clock.value("bolt", speed: 1 / 2.4, period: 1) * 2 * .pi)
        ctx.fill(bolt, with: .color(Theme.canvas.opacity(glow)))
    }
}
