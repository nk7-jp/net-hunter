import SwiftUI

struct DashboardView: View {
    @Environment(DashboardModel.self) private var model
    @Environment(WiFiModel.self) private var wifi
    @Environment(IPInfoModel.self) private var ip
    @Environment(VPNStatusModel.self) private var vpn
    @Environment(ReachCheckModel.self) private var reach
    @Environment(TracerouteModel.self) private var trace
    @Environment(DNSBenchModel.self) private var dns
    @Environment(SpeedTestModel.self) private var speed
    @Environment(LANScanner.self) private var lan
    @Environment(\.openTool) private var openTool

    private var models: DashboardModel.Models {
        .init(wifi: wifi, ip: ip, vpn: vpn, reach: reach, trace: trace, dns: dns, speed: speed, lan: lan)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header(model)
                FindingsPanel(findings: model.findings(models), hasRun: model.lastRun != nil, running: model.running)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 14, alignment: .top)], alignment: .leading, spacing: 14) {
                    wifiCard
                    pingCard
                    speedCard
                    dnsCard
                    addressCard
                    reachCard
                    traceCard
                    vpnCard
                    lanCard
                }
            }
            .padding()
        }
        .navigationTitle("診断")
    }

    // MARK: - Header

    private func header(_ model: DashboardModel) -> some View {
        @Bindable var model = model
        return HStack(alignment: .center, spacing: 14) {
            if model.running {
                Button("止める") { model.cancel(models) }
                    .controlSize(.large)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(model.stepText ?? "")（\(model.stepIndex)/\(model.stepCount)）").bold()
                    ProgressView(value: Double(max(model.stepIndex - 1, 0)), total: Double(max(model.stepCount, 1)))
                        .frame(width: 220)
                }
            } else {
                Button {
                    Task { await model.run(models) }
                } label: {
                    Label("診断する", systemImage: "stethoscope").font(.title3.bold()).padding(.horizontal, 8).padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(speed.running || reach.running || dns.running || lan.scanning)
                Text(estimate(model)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Toggle("速度テスト", isOn: $model.includeSpeed)
                Toggle("DNS 速度比べ", isOn: $model.includeDNSBench)
                Toggle("LAN の機器", isOn: $model.includeLAN)
            }
            .toggleStyle(.checkbox)
            .font(.caption)
            .disabled(model.running)
        }
    }

    private func estimate(_ model: DashboardModel) -> String {
        var s = 30
        if model.includeSpeed { s += 30 }
        if model.includeDNSBench { s += 10 }
        if model.includeLAN { s += 30 }
        let last = model.lastRun.map { "前回 \($0.formatted(date: .omitted, time: .shortened))・" } ?? ""
        return "\(last)約 \(s >= 60 ? "\(s / 60) 分\(s % 60 >= 30 ? "半" : "")" : "\(s) 秒")"
    }

    // MARK: - Cards

    private var wifiCard: some View {
        let w = wifi.current
        return DashCard(title: "Wi-Fi", symbol: "wifi", tool: .wifi,
                        value: w.connected ? "\(w.rssi)" : "-", unit: w.connected ? "dBm" : "",
                        color: w.connected ? (w.rssi >= -60 ? .green : w.rssi >= -70 ? .orange : .red) : .secondary) {
            if w.connected {
                Text(w.ssid ?? "（名前不明）").bold().lineLimit(1)
                Text("\(w.band.rawValue)・ch\(w.channel)・\(w.widthMHz) MHz・\(Int(w.txRate)) Mbps").foregroundStyle(.secondary)
                let crowd = model.crowding(wifi)
                if !wifi.networks.isEmpty { Text("同じ帯の強い Wi-Fi: \(crowd) 個").foregroundStyle(.secondary) }
            } else {
                Text(w.powerOn ? "Wi-Fi につながっていません" : "Wi-Fi はオフです").foregroundStyle(.secondary)
            }
        }
    }

    private var pingCard: some View {
        DashCard(title: "応答時間", symbol: "waveform.path.ecg", tool: .ping,
                 value: model.internet?.avg.map { String(format: "%.0f", $0) } ?? "-", unit: "ms",
                 color: (model.internet?.lossPercent ?? 0) > 0 ? .red : .primary) {
            pingLine("ルーター", model.gateway)
            pingLine("インターネット", model.internet)
        }
    }

    @ViewBuilder
    private func pingLine(_ label: String, _ p: PingSummary?) -> some View {
        if let p {
            HStack {
                Text(label).foregroundStyle(.secondary)
                Spacer()
                Text(p.avg.map { String(format: "%.1f ms", $0) } ?? "応答なし").monospacedDigit()
                Text("損失 \(Int(p.lossPercent))%").monospacedDigit()
                    .foregroundStyle(p.lossPercent > 0 ? .red : .secondary)
            }
        } else {
            HStack { Text(label).foregroundStyle(.secondary); Spacer(); Text("-") }
        }
    }

    private var speedCard: some View {
        let r = speed.current ?? speed.history.first
        return DashCard(title: "速度", symbol: "speedometer", tool: .speed,
                        value: r?.downMbps.map { String(format: $0 >= 100 ? "%.0f" : "%.1f", $0) } ?? "-", unit: "Mbps 下り") {
            if speed.running {
                Text(speed.phase.title).foregroundStyle(.secondary)
            }
            if let r {
                Text("上り \(r.upMbps.map { String(format: "%.0f", $0) } ?? "-") Mbps・応答 \(r.latencyMs.map { String(format: "%.0f", $0) } ?? "-") ms")
                    .foregroundStyle(.secondary)
                if let l = [r.loadedDownLatencyMs, r.loadedUpLatencyMs].compactMap({ $0 }).max() {
                    Text("混雑時の応答 \(Int(l)) ms").foregroundStyle(.secondary)
                }
                Text(r.date.formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(.tertiary)
            }
        }
    }

    private var dnsCard: some View {
        let sys = dns.system
        return DashCard(title: "DNS", symbol: "magnifyingglass", tool: .dnsBench,
                        value: sys?.median.map { "\(Int($0))" } ?? "-", unit: "ms（今の設定）") {
            if let first = ip.snapshot.dnsServers.first {
                Text(first).monospaced().foregroundStyle(.secondary)
            }
            if dns.running { ProgressView(value: dns.progress) }
            if let best = dns.fastest, let b = best.median, dns.lastRun != nil {
                Text("最速: \(best.resolver.name)・\(best.resolver.transport == "UDP 53" ? "UDP" : "DoH") \(Int(b)) ms").foregroundStyle(.secondary)
            }
        }
    }

    private var addressCard: some View {
        let s = ip.snapshot
        return DashCard(title: "IP・ネットワーク", symbol: "globe", tool: .ipinfo,
                        value: s.external4.network.map { "AS\($0.asn)" } ?? "-", unit: "") {
            if let n = s.external4.network { Text(TracerouteModel.shortName(n.name)).bold().lineLimit(1) }
            Text("外: \(s.external4.ip ?? "-")").monospaced().foregroundStyle(.secondary).lineLimit(1)
            Text("内: \(s.ipv4 ?? "-")").monospaced().foregroundStyle(.secondary)
            Text(s.external6.ip != nil ? "IPv6 あり" : "IPv6 なし").foregroundStyle(.secondary)
        }
    }

    private var reachCard: some View {
        let blocked = reach.verdicts.filter { $0.level == .blocked }.count
        let limited = reach.verdicts.filter { $0.level == .limited }.count
        return DashCard(title: "通信の制限", symbol: "checklist", tool: .reach,
                        value: reach.hasResults ? (blocked + limited == 0 ? "なし" : "\(blocked + limited)") : "-",
                        unit: reach.hasResults && blocked + limited > 0 ? "件" : "",
                        color: blocked > 0 ? .red : limited > 0 ? .orange : .green) {
            if reach.running { Text("調べています…").foregroundStyle(.secondary) }
            if reach.hasResults { Text(reach.headline).foregroundStyle(.secondary).lineLimit(3) }
        }
    }

    private var traceCard: some View {
        DashCard(title: "経路（\(trace.target)）", symbol: "point.topleft.down.to.point.bottomright.curvepath", tool: .trace,
                 value: trace.hops.isEmpty ? "-" : "\(trace.hops.count)", unit: trace.hops.isEmpty ? "" : "段") {
            if trace.running { Text("たどっています…").foregroundStyle(.secondary) }
            let segs = trace.segments.filter { !$0.label.hasPrefix("LAN") }.map(\.label)
            if !segs.isEmpty { Text(segs.joined(separator: " → ")).foregroundStyle(.secondary).lineLimit(3) }
            if trace.finished { Text(trace.reached ? "相手に届きました" : "途中から応答なし").foregroundStyle(.secondary) }
        }
    }

    private var vpnCard: some View {
        let warp = vpn.traces.first { $0.warp == "on" || $0.warp == "plus" }
        let service = vpn.services.first(where: \.connected)
        return DashCard(title: "VPN", symbol: "lock.shield", tool: .vpn,
                        value: vpn.lastUpdate == nil ? "-" : (warp != nil ? "WARP" : service != nil ? "オン" : "オフ"), unit: "") {
            if let service { Text(service.name).foregroundStyle(.secondary) }
            if let t = vpn.traces.first(where: { $0.colo != nil }) {
                Text("出口 \(t.colo ?? "")　\(TraceColoNames.name(t.colo ?? "") ?? "")").foregroundStyle(.secondary)
            }
        }
    }

    private var lanCard: some View {
        DashCard(title: "LAN の機器", symbol: "network", tool: .lan,
                 value: lan.devices.isEmpty ? "-" : "\(lan.devices.count)", unit: lan.devices.isEmpty ? "" : "台") {
            if lan.scanning { ProgressView(value: lan.progress) }
            if let t = lan.lastScan { Text("調べた時刻 \(t.formatted(date: .omitted, time: .shortened))").foregroundStyle(.secondary) }
            else { Text("診断に含めるか、LAN の機器で調べます").foregroundStyle(.secondary) }
        }
    }
}

private struct FindingsPanel: View {
    let findings: [DashFinding]
    let hasRun: Bool
    let running: Bool
    @Environment(\.openTool) private var openTool

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: overallSymbol).font(.title).foregroundStyle(overallColor)
                    Text(headline).font(.title2.bold())
                }
                ForEach(findings) { f in
                    Button { if let t = f.tool { openTool(t) } } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: symbol(f.level)).foregroundStyle(color(f.level))
                            Text(f.text).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            if f.tool != nil { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary) }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
        }
    }

    private var worst: DashFinding.Level? { findings.map(\.level).min() }

    private var headline: String {
        if running && !hasRun { return "診断しています…" }
        if !hasRun { return "「診断する」を押すと、Wi-Fi から先のインターネットまでをまとめて調べます" }
        switch worst {
        case .bad: return "問題があります"
        case .warn: return "気になる点があります"
        default: return "良好です"
        }
    }
    private var overallSymbol: String {
        guard hasRun else { return "stethoscope" }
        switch worst {
        case .bad: return "xmark.octagon.fill"
        case .warn: return "exclamationmark.triangle.fill"
        default: return "checkmark.seal.fill"
        }
    }
    private var overallColor: Color {
        guard hasRun else { return .accentColor }
        switch worst {
        case .bad: return .red
        case .warn: return .orange
        default: return .green
        }
    }
    private func symbol(_ l: DashFinding.Level) -> String {
        switch l {
        case .bad: "xmark.octagon.fill"
        case .warn: "exclamationmark.triangle.fill"
        case .info: "info.circle.fill"
        case .ok: "checkmark.circle.fill"
        }
    }
    private func color(_ l: DashFinding.Level) -> Color {
        switch l {
        case .bad: .red
        case .warn: .orange
        case .info: .blue
        case .ok: .green
        }
    }
}

/// One tile: a big number, a few lines under it, and a click through to the tool.
private struct DashCard<Content: View>: View {
    let title: String
    let symbol: String
    let tool: Tool
    let value: String
    let unit: String
    var color: Color = .primary
    @ViewBuilder let content: Content
    @Environment(\.openTool) private var openTool
    @State private var hover = false

    var body: some View {
        Button { openTool(tool) } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label(title, systemImage: symbol).font(.headline).lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(hover ? .secondary : .tertiary)
                }
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(value).font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.6)
                    Text(unit).font(.caption).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 2) { content }.font(.callout)
            }
            .frame(maxWidth: .infinity, minHeight: 130, alignment: .topLeading)
            .padding(12)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(hover ? Color.accentColor.opacity(0.5) : .clear))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}
