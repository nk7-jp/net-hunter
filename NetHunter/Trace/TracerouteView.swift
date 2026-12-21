import SwiftUI
import Charts

struct TracerouteView: View {
    @Environment(TracerouteModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                TextField("相手（名前か IP）", text: $model.target)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
                    .onSubmit { model.start() }
                Menu("よく使う相手") {
                    ForEach(TracerouteModel.presets, id: \.self) { p in Button(p) { model.target = p } }
                }
                .fixedSize()
                Picker("方式", selection: $model.proto) {
                    ForEach(TraceProtocol.allCases) { p in
                        Text(p.title).tag(p).disabled(p == .tcp && model.useIPv6)
                    }
                }
                .fixedSize()
                Picker("", selection: $model.useIPv6) {
                    Text("IPv4").tag(false)
                    Text("IPv6").tag(true)
                }
                .pickerStyle(.segmented)
                .fixedSize()
                if model.running {
                    Button("止める") { model.stop() }
                    ProgressView().controlSize(.small)
                } else {
                    Button("調べる") { model.start() }.buttonStyle(.borderedProminent)
                }
                Spacer()
            }

            if let m = model.message {
                Text(m).foregroundStyle(.orange)
            }

            if model.hops.isEmpty && !model.running {
                Text("相手までに通るルーターを順にたどり、それぞれの応答時間とネットワーク（会社）を表示します。大学など UDP が止められている所では ICMP か TCP 443 を選んでください。")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                if !model.segments.isEmpty { RouteStrip(segments: model.segments) }
                if !model.findings.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(model.findings, id: \.self) { f in
                            Label(f, systemImage: "info.circle").labelStyle(.titleAndIcon)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                HopChart(hops: model.hops, floor: model.floor)
                    .frame(height: 140)
                HopTable()
            }
        }
        .padding()
        .navigationTitle("traceroute（経路）")
    }
}

/// The networks the path goes through, left to right.
private struct RouteStrip: View {
    let segments: [TraceSegment]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                Text("自分").font(.caption.bold())
                ForEach(segments) { s in
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(s.label).font(.caption.bold()).lineLimit(1)
                        Text("\(s.id == s.lastHop ? "\(s.id)" : "\(s.id)〜\(s.lastHop)") 段\(s.country.map { "・\($0)" } ?? "")")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(segmentColor(s.label).opacity(0.18), in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }
    }
}

func segmentColor(_ label: String) -> Color {
    if label.hasPrefix("LAN") || label == "CGNAT" { return .gray }
    let palette: [Color] = [.blue, .teal, .purple, .orange, .green, .pink, .indigo, .brown]
    let hash = label.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xffff }
    return palette[hash % palette.count]
}

private struct HopChart: View {
    let hops: [TraceHop]
    let floor: [Int: Double]

    var body: some View {
        Chart {
            ForEach(hops) { hop in
                ForEach(Array(hop.times.enumerated()), id: \.offset) { _, ms in
                    PointMark(x: .value("段", Double(hop.id)), y: .value("ms", ms))
                        .symbolSize(18)
                        .foregroundStyle(.secondary)
                }
                if let f = floor[hop.id] {
                    LineMark(x: .value("段", Double(hop.id)), y: .value("ms", f))
                        .foregroundStyle(.blue)
                        .interpolationMethod(.stepEnd)
                }
            }
        }
        .chartXAxisLabel("段")
        .chartYAxisLabel("ms")
        .chartXScale(domain: 0.5...Double(max(hops.count, 5)) + 0.5)
    }
}

private struct HopTable: View {
    @Environment(TracerouteModel.self) private var model

    var body: some View {
        Table(model.hops) {
            TableColumn("段") { h in Text("\(h.id)").monospacedDigit() }
                .width(28)
            TableColumn("IP") { h in
                HStack(spacing: 4) {
                    Text(h.ip ?? "*").monospaced().textSelection(.enabled)
                    if h.ips.count > 1 {
                        Text("他\(h.ips.count - 1)").font(.caption2).foregroundStyle(.secondary)
                            .help(h.ips.dropFirst().joined(separator: "\n"))
                    }
                }
            }
            .width(min: 120, ideal: 150)
            TableColumn("名前") { h in
                Text(h.ip.flatMap { model.hostnames[$0] } ?? "").lineLimit(1).foregroundStyle(.secondary)
                    .help(h.ip.flatMap { model.hostnames[$0] } ?? "")
            }
            .width(min: 120, ideal: 220)
            TableColumn("ネットワーク") { h in
                if h.ip != nil {
                    let label = model.networkLabel(h.ip)
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 2).fill(segmentColor(label)).frame(width: 4, height: 14)
                        Text(label).lineLimit(1)
                        if let cc = h.ip.flatMap({ model.networks[$0]?.country }) {
                            Text(cc).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .help(h.ip.flatMap { model.networks[$0]?.name } ?? label)
                }
            }
            .width(min: 120, ideal: 200)
            TableColumn("応答（3回）") { h in
                HStack(spacing: 8) {
                    ForEach(Array(h.probes.prefix(3).enumerated()), id: \.offset) { _, p in
                        Text(p.ms.map { String(format: "%.1f", $0) } ?? "*")
                            .monospacedDigit()
                            .foregroundStyle(p.ms == nil ? Color.secondary : msColor(p.ms!))
                            .frame(width: 44, alignment: .trailing)
                    }
                    if let n = h.note { Text(n).font(.caption).foregroundStyle(.red) }
                }
            }
            .width(min: 160, ideal: 180)
        }
    }

    private func msColor(_ ms: Double) -> Color {
        ms < 30 ? .primary : ms < 100 ? .orange : .red
    }
}
