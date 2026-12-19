import SwiftUI

/// One row per network: a bar over the channels it uses, coloured by signal strength. Nothing overlaps.
struct ChannelLanes: View {
    let networks: [NearbyNetwork]
    let band: WiFiBand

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
        case .ghz5: [36, 44, 52, 60, 100, 108, 116, 124, 132, 140, 149, 157, 165, 173]
        case .ghz6: Array(stride(from: 1, through: 233, by: 16))
        case .unknown: []
        }
    }

    private let nameWidth = 190.0
    private let rowHeight = 20.0

    private var rows: [NearbyNetwork] {
        networks.sorted { ($0.center, -$0.rssi) < ($1.center, -$1.rssi) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            axis
            if rows.isEmpty {
                Text("この帯域のネットワークは見つかっていません")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            }
            ForEach(rows) { n in
                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        if n.isCurrent { Image(systemName: "checkmark.circle.fill").foregroundStyle(.blue).font(.caption) }
                        Text(n.displayName)
                            .fontWeight(n.isCurrent ? .bold : .regular)
                            .foregroundStyle(n.isHidden ? .secondary : .primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .font(.callout)
                    .frame(width: nameWidth - 6, alignment: .trailing)
                    GeometryReader { geo in
                        let x0 = position(n.center - Double(n.widthMHz) / 10, width: geo.size.width)
                        let x1 = position(n.center + Double(n.widthMHz) / 10, width: geo.size.width)
                        ZStack(alignment: .leading) {
                            ForEach(ticks, id: \.self) { ch in
                                Rectangle().fill(.quaternary).frame(width: 0.5)
                                    .offset(x: position(Double(ch), width: geo.size.width))
                            }
                            RoundedRectangle(cornerRadius: 4)
                                .fill(rssiColor(n.rssi).opacity(n.isHidden ? 0.35 : 0.75))
                                .overlay(RoundedRectangle(cornerRadius: 4)
                                    .stroke(n.isCurrent ? Color.blue : .clear, lineWidth: 2))
                                .frame(width: max(4, x1 - x0), height: rowHeight - 6)
                                .offset(x: x0)
                                .help("\(n.displayName)　\(n.rssi) dBm　ch \(n.channel)　\(n.widthMHz) MHz")
                            Text("\(n.rssi)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .offset(x: x1 + 4)
                        }
                        .frame(height: geo.size.height)
                    }
                }
                .frame(height: rowHeight)
            }
        }
    }

    private var axis: some View {
        HStack(spacing: 6) {
            Text("ch").font(.caption).foregroundStyle(.secondary).frame(width: nameWidth - 6, alignment: .trailing)
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    ForEach(ticks, id: \.self) { ch in
                        Text("\(ch)").font(.system(size: 9)).foregroundStyle(.secondary)
                            .fixedSize()
                            .position(x: position(Double(ch), width: geo.size.width), y: 7)
                    }
                }
            }
        }
        .frame(height: 16)
    }

    private func position(_ channel: Double, width: Double) -> Double {
        (channel - range.lowerBound) / (range.upperBound - range.lowerBound) * width
    }
}
