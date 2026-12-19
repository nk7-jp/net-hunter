import SwiftUI

/// Draws each network as a hump over the channels it covers; height is its signal strength.
struct ChannelChart: View {
    let networks: [NearbyNetwork]
    let band: WiFiBand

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

            // humps, weakest first so the strong ones sit on top
            for n in networks.sorted(by: { $0.rssi < $1.rssi }) {
                let half = Double(n.widthMHz) / 5 / 2   // in channel numbers
                let c = n.center
                let x0 = x(c - half), x1 = x(c + half)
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
                let color = n.isCurrent ? Color.blue : Self.color(for: n.displayName)
                context.fill(path, with: .color(color.opacity(n.isCurrent ? 0.28 : 0.12)))
                context.stroke(path, with: .color(color), lineWidth: n.isCurrent ? 2.5 : 1.2)
                context.draw(Text(n.displayName).font(.system(size: 10, weight: n.isCurrent ? .bold : .regular)).foregroundStyle(color),
                             at: CGPoint(x: (x0 + x1) / 2, y: peak - 7))
            }

            if networks.isEmpty {
                context.draw(Text("この帯域のネットワークは見つかっていません").foregroundStyle(.secondary),
                             at: CGPoint(x: plot.midX, y: plot.midY))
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
