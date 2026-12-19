import SwiftUI

/// Draws each network as a hump over the channels it covers; height is its signal strength.
struct ChannelChart: View {
    let networks: [NearbyNetwork]
    let band: WiFiBand

    @State private var hover: CGPoint?

    private let minDBm = -100.0
    private let maxDBm = -20.0

    private var range: ClosedRange<Double> {
        switch band {
        case .ghz24: -1...16
        case .ghz5: 30...180
        case .ghz6: -3...237
        case .unknown: 0...1
        }
    }

    private var ticks: [Int] {
        switch band {
        case .ghz24: Array(1...14)
        case .ghz5: [36, 40, 44, 48, 52, 56, 60, 64, 100, 104, 108, 112, 116, 120, 124, 128, 132, 136, 140, 144, 149, 153, 157, 161, 165, 169, 173, 177]
        case .ghz6: Array(stride(from: 1, through: 233, by: 16))
        case .unknown: []
        }
    }

    var body: some View {
        Canvas { context, size in
            let left = 40.0, bottom = 22.0, top = 8.0
            let plot = CGRect(x: left, y: top, width: size.width - left - 8, height: size.height - top - bottom)

            func x(_ channel: Double) -> Double {
                plot.minX + (channel - range.lowerBound) / (range.upperBound - range.lowerBound) * plot.width
            }
            func y(_ dbm: Double) -> Double {
                plot.maxY - (max(minDBm, min(maxDBm, dbm)) - minDBm) / (maxDBm - minDBm) * plot.height
            }

            // grid
            for dbm in stride(from: -90.0, through: -30.0, by: 10.0) {
                var line = Path()
                line.move(to: CGPoint(x: plot.minX, y: y(dbm)))
                line.addLine(to: CGPoint(x: plot.maxX, y: y(dbm)))
                context.stroke(line, with: .color(.secondary.opacity(0.18)), lineWidth: 0.5)
                context.draw(Text("\(Int(dbm))").font(.system(size: 9)).foregroundStyle(.secondary),
                             at: CGPoint(x: plot.minX - 6, y: y(dbm)), anchor: .trailing)
            }
            let labelEvery = band == .ghz5 ? 2 : 1
            for (i, ch) in ticks.enumerated() {
                let px = x(Double(ch))
                var tick = Path()
                tick.move(to: CGPoint(x: px, y: plot.maxY))
                tick.addLine(to: CGPoint(x: px, y: plot.maxY + 3))
                context.stroke(tick, with: .color(.secondary), lineWidth: 0.5)
                if i % labelEvery == 0 {
                    context.draw(Text("\(ch)").font(.system(size: 9)).foregroundStyle(.secondary),
                                 at: CGPoint(x: px, y: plot.maxY + 12))
                }
            }
            var axis = Path()
            axis.move(to: CGPoint(x: plot.minX, y: plot.maxY))
            axis.addLine(to: CGPoint(x: plot.maxX, y: plot.maxY))
            context.stroke(axis, with: .color(.secondary), lineWidth: 0.7)

            func span(_ n: NearbyNetwork) -> (Double, Double) {
                let half = Double(n.widthMHz) / 5 / 2   // in channel numbers
                return (x(n.center - half), x(n.center + half))
            }

            // The hump under the pointer: among those covering it, the one whose top is nearest above it.
            var hovered: NearbyNetwork?
            if let p = hover, plot.contains(p) {
                hovered = networks
                    .filter { let (a, b) = span($0); return p.x >= a && p.x <= b && y(Double($0.rssi)) <= p.y + 4 }
                    .max { y(Double($0.rssi)) < y(Double($1.rssi)) }
            }

            // Names only for the connected network and the strongest few visible ones.
            let labelled = Set(networks.filter { !$0.isHidden && $0.rssi >= -82 }
                .sorted { $0.rssi > $1.rssi }.prefix(8).map(\.id))
                .union(networks.filter(\.isCurrent).map(\.id))
            var placed: [CGRect] = []

            // humps, weakest first so the strong ones sit on top
            for n in networks.sorted(by: { $0.rssi < $1.rssi }) {
                let (x0, x1) = span(n)
                let slope = (x1 - x0) * 0.12
                let peak = y(Double(n.rssi))
                var path = Path()
                path.move(to: CGPoint(x: x0, y: plot.maxY))
                path.addCurve(to: CGPoint(x: x0 + slope * 2, y: peak),
                              control1: CGPoint(x: x0 + slope, y: plot.maxY),
                              control2: CGPoint(x: x0 + slope, y: peak))
                path.addLine(to: CGPoint(x: x1 - slope * 2, y: peak))
                path.addCurve(to: CGPoint(x: x1, y: plot.maxY),
                              control1: CGPoint(x: x1 - slope, y: peak),
                              control2: CGPoint(x: x1 - slope, y: plot.maxY))
                let isHovered = hovered?.id == n.id
                let dimmed = hovered != nil && !isHovered
                let color: Color = n.isHidden ? .gray : (n.isCurrent ? .blue : Self.color(for: n.displayName))
                let strength = n.isHidden ? 0.5 : 1.0
                context.fill(path, with: .color(color.opacity((isHovered ? 0.35 : n.isCurrent ? 0.25 : 0.10) * strength * (dimmed ? 0.5 : 1))))
                context.stroke(path, with: .color(color.opacity((dimmed ? 0.35 : 1) * strength)),
                               lineWidth: isHovered ? 3 : n.isCurrent ? 2.5 : 1.1)

                guard labelled.contains(n.id), hovered == nil || isHovered else { continue }
                let text = Text(n.displayName).font(.system(size: 10.5, weight: n.isCurrent ? .bold : .medium)).foregroundStyle(color)
                let resolved = context.resolve(text)
                let textSize = resolved.measure(in: CGSize(width: 400, height: 40))
                var rect = CGRect(x: (x0 + x1) / 2 - textSize.width / 2, y: peak - 4 - textSize.height,
                                  width: textSize.width, height: textSize.height)
                while placed.contains(where: { $0.insetBy(dx: -3, dy: -1).intersects(rect) }) && rect.minY > plot.minY {
                    rect.origin.y -= textSize.height + 1
                }
                placed.append(rect)
                context.draw(resolved, in: rect)
            }

            // tooltip for the hovered hump
            if let n = hovered, let p = hover {
                let lines = [n.displayName + (n.isCurrent ? "（接続中）" : ""),
                             "\(n.rssi) dBm　ch \(n.channel)　\(n.widthMHz) MHz",
                             [n.security, n.vendor].compactMap { $0 }.joined(separator: "　"),
                             n.sameDeviceAs.map { "\($0) と同じ機器（推測）" }].compactMap { $0 }.filter { !$0.isEmpty }
                let tip = context.resolve(Text(lines.joined(separator: "\n")).font(.system(size: 11)))
                let size = tip.measure(in: CGSize(width: 320, height: 200))
                var box = CGRect(x: p.x + 14, y: p.y + 10, width: size.width + 14, height: size.height + 10)
                if box.maxX > plot.maxX { box.origin.x = p.x - box.width - 10 }
                if box.maxY > plot.maxY { box.origin.y = p.y - box.height - 8 }
                context.fill(Path(roundedRect: box, cornerRadius: 6), with: .color(Color(nsColor: .windowBackgroundColor).opacity(0.95)))
                context.stroke(Path(roundedRect: box, cornerRadius: 6), with: .color(.secondary.opacity(0.4)), lineWidth: 0.5)
                context.draw(tip, in: box.insetBy(dx: 7, dy: 5))
            }

            if networks.isEmpty {
                context.draw(Text("この帯域のネットワークは見つかっていません").foregroundStyle(.secondary),
                             at: CGPoint(x: plot.midX, y: plot.midY))
            }
        }
        .onContinuousHover { phase in
            switch phase {
            case .active(let location): hover = location
            case .ended: hover = nil
            }
        }
    }

    static func color(for name: String) -> Color {
        let palette: [Color] = [.green, .orange, .pink, .purple, .teal, .yellow, .mint, .indigo, .red, .cyan, .brown]
        var hash: UInt64 = 5381
        for b in name.utf8 { hash = hash &* 33 &+ UInt64(b) }
        return palette[Int(hash % UInt64(palette.count))]
    }
}
