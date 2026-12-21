import Charts
import MapKit
import SwiftUI

/// One row per stage: size, how many requests ran, the median and the state.
struct StageTable: View {
    let stages: [StageRow]

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) {
            GridRow {
                ForEach(["向き", "大きさ", "回数", "中央値", "最大", "状態"], id: \.self) {
                    Text($0).font(.caption).foregroundStyle(.secondary)
                }
            }
            Divider()
            ForEach(stages) { s in
                GridRow {
                    Text(s.direction).foregroundStyle(s.spec.upload ? Color.purple : Color.blue)
                    Text(s.sizeLabel).monospacedDigit()
                    Text("\(s.done) / \(s.spec.count)").monospacedDigit().foregroundStyle(.secondary)
                    Text(s.median.map { String(format: "%.0f Mbps", $0) } ?? (s.done > 0 ? "短すぎて測れず" : "-"))
                        .monospacedDigit()
                    Text(s.mbps.max().map { String(format: "%.0f", $0) } ?? "-").monospacedDigit().foregroundStyle(.secondary)
                    HStack(spacing: 4) {
                        if s.status == .running { ProgressView().controlSize(.mini) }
                        Text(s.status.title)
                            .foregroundStyle(s.status == .done ? Color.secondary : s.status == .running ? Color.primary : Color.orange)
                    }
                }
                .font(.callout)
            }
        }
    }
}

/// A dot per request, grouped by size, with the final value (90th percentile) as a line.
struct RequestDots: View {
    let direction: String
    let points: [RequestPoint]
    let sizes: [String]
    let result: Double?
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(direction).font(.headline).foregroundStyle(color)
                Spacer()
                if let result { Text(String(format: "結果 %.0f Mbps（上位10%%の手前）", result)).font(.caption).foregroundStyle(.secondary) }
            }
            Chart {
                ForEach(points) { p in
                    PointMark(x: .value("大きさ", p.size), y: .value("Mbps", p.mbps))
                        .foregroundStyle(color.opacity(0.75))
                        .symbolSize(30)
                }
                if let result {
                    RuleMark(y: .value("結果", result))
                        .foregroundStyle(color)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
            }
            .chartXScale(domain: sizes)
            .chartYAxisLabel("Mbps")
            .frame(height: 160)
        }
    }
}

/// Latency over the whole test: idle, while downloading and while uploading.
struct LatencyTimeline: View {
    let points: [LatencyPoint]

    var body: some View {
        Chart(points) { p in
            PointMark(x: .value("秒", p.seconds), y: .value("ms", p.ms))
                .foregroundStyle(by: .value("状態", p.kind))
                .symbolSize(18)
        }
        .chartForegroundStyleScale(domain: ["待機中", "下り中", "上り中"], range: [Color.gray, Color.blue, Color.purple])
        .chartXAxisLabel("経過（秒）")
        .chartYAxisLabel("応答時間 ms")
        .frame(height: 150)
    }
}

struct UsageHints: View {
    let hints: [UsageHint]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(hints) { h in
                HStack(alignment: .firstTextBaseline) {
                    Text(h.id).frame(width: 120, alignment: .leading)
                    HStack(spacing: 3) {
                        ForEach(0..<4) { i in
                            Capsule().fill(i <= h.grade ? color(h.grade) : Color.secondary.opacity(0.2))
                                .frame(width: 18, height: 6)
                        }
                    }
                    Text(h.gradeTitle).bold().foregroundStyle(color(h.grade)).frame(width: 80, alignment: .leading)
                    Text(h.reason).font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("目安です。回線の契約や時間帯でも変わります。").font(.caption2).foregroundStyle(.tertiary)
        }
    }

    private func color(_ grade: Int) -> Color {
        [Color.red, .orange, .green, .green][grade]
    }
}

/// Where the Cloudflare server is, and this Mac's connection to it.
struct ServerLocationPanel: View {
    let info: ServerInfo
    @State private var location = LocationPeek()
    @State private var camera: MapCameraPosition = .automatic

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Map(position: $camera) {
                if let place = info.place {
                    Marker("Cloudflare \(place.city)", systemImage: "server.rack", coordinate: place.coordinate)
                        .tint(.orange)
                    if let me = location.coordinate {
                        MapPolyline(coordinates: [me, place.coordinate])
                            .stroke(.orange, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    }
                }
                if let me = location.coordinate {
                    Marker("この Mac（だいたいの位置）", systemImage: "laptopcomputer", coordinate: me).tint(.blue)
                }
            }
            .mapStyle(.standard(pointsOfInterest: .excludingAll))
            .frame(width: 300, height: 190)
            .clipShape(RoundedRectangle(cornerRadius: 8))

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 7) {
                row("サーバーの場所", info.place.map { "\($0.city)（\(info.colo ?? "")）" } ?? info.colo ?? "-")
                row("接続方式", [info.ipVersion, info.httpProtocol?.uppercased()].compactMap { $0 }.joined(separator: "・"))
                GridRow {
                    Text("ネットワーク").foregroundStyle(.secondary)
                    HStack(spacing: 4) {
                        Text(info.asName ?? "-").textSelection(.enabled)
                        if let asn = info.asn, let url = URL(string: "https://radar.cloudflare.com/as\(asn)") {
                            Link("AS\(asn)", destination: url).help("Cloudflare Radar で開く")
                        }
                    }
                }
                GridRow {
                    Text("自分の IP アドレス").foregroundStyle(.secondary)
                    if let ip = info.ip, let url = URL(string: "https://radar.cloudflare.com/ip/\(ip)") {
                        Link(ip, destination: url).help("Cloudflare Radar で開く")
                    } else {
                        Text("-")
                    }
                }
                row("国・地域", info.country ?? "-")
                row("現在地", location.coordinate != nil ? "地図に表示（保存しません）"
                    : location.allowed ? "取得中…" : "位置情報が許可されていないため出しません")
                if let km = distanceKm {
                    row("サーバーまで", String(format: "直線で約 %.0f km", km))
                }
            }
            .font(.callout)
        }
        .onAppear { location.refresh() }
        // fit both pins once this Mac's location arrives
        .onChange(of: location.coordinate?.latitude) { camera = .automatic }
    }

    private var distanceKm: Double? {
        guard let me = location.coordinate, let place = info.place else { return nil }
        return CLLocation(latitude: me.latitude, longitude: me.longitude)
            .distance(from: CLLocation(latitude: place.latitude, longitude: place.longitude)) / 1000
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value.isEmpty ? "-" : value).textSelection(.enabled)
        }
    }
}
