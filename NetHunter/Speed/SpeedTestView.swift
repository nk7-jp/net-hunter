import Charts
import SwiftUI

struct SpeedTestView: View {
    @Environment(SpeedTestModel.self) private var model
    @Environment(WiFiModel.self) private var wifi
    @State private var selection = Set<SpeedResult.ID>()

    var body: some View {
        @Bindable var model = model
        ScrollView {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Picker("計測先", selection: $model.engine) {
                    ForEach(SpeedEngine.allCases) { Text($0.title).tag($0) }
                }
                .fixedSize()
                .disabled(model.running)
                Button(model.running ? "中止" : "計測する") {
                    if model.running {
                        model.cancel()
                    } else {
                        model.start(wifi: wifi.current, isScanning: { wifi.scanning }) { paused in wifi.scansPaused = paused }
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                if model.running { ProgressView().controlSize(.small) }
                Text(model.phase.title)
                    .foregroundStyle({ if case .failed = model.phase { return Color.red } else { return Color.secondary } }())
                Spacer()
                Text("1回で数百 MB 使うことがあります")
                    .font(.caption).foregroundStyle(.secondary)
            }

            HStack(alignment: .top, spacing: 26) {
                SpeedFigure(title: "下り", value: model.phase == .download ? model.liveMbps : model.current?.downMbps, unit: "Mbps", color: .blue)
                SpeedFigure(title: "上り", value: model.phase == .upload ? model.liveMbps : model.current?.upMbps, unit: "Mbps", color: .purple)
                Stat(title: "応答時間", value: fmt(model.current?.latencyMs), unit: "ms")
                Stat(title: "ジッター", value: fmt(model.current?.jitterMs), unit: "ms")
                Stat(title: "下り中の遅延", value: fmt(model.current?.loadedDownLatencyMs), unit: "ms",
                     color: loadColor(model.current?.loadedDownLatencyMs, base: model.current?.latencyMs))
                Stat(title: "上り中の遅延", value: fmt(model.current?.loadedUpLatencyMs), unit: "ms",
                     color: loadColor(model.current?.loadedUpLatencyMs, base: model.current?.latencyMs))
                VStack(alignment: .leading, spacing: 2) {
                    Text("計測先").font(.caption).foregroundStyle(.secondary)
                    Text(model.current?.server ?? "-").font(.title3.bold())
                    if let r = model.current, r.rssi != nil {
                        Text("\(r.ssid ?? "（名前不明）")\n\(r.band ?? "") ch \(r.channel ?? 0)　\(r.rssi ?? 0) dBm")
                            .font(.caption).foregroundStyle(.secondary).fixedSize()
                    }
                }
            }

            if model.engine == .staged && !model.stages.isEmpty {
                stagedDetails
            } else if model.engine == .cloudflare || model.engine == .apple {
            GroupBox {
                Chart(model.points) { p in
                    LineMark(x: .value("秒", p.seconds), y: .value("Mbps", p.mbps))
                        .foregroundStyle(by: .value("向き", p.direction))
                        .interpolationMethod(.monotone)
                }
                .chartForegroundStyleScale(domain: ["下り", "上り"], range: [Color.blue, Color.purple])
                .chartXAxisLabel("秒")
                .chartYAxisLabel("Mbps")
                .frame(height: 200)
            }
            }

            if let info = model.serverInfo, model.current?.engine != .apple {
                GroupBox("サーバーの場所") { ServerLocationPanel(info: info).padding(4) }
            }
            if let r = model.current, model.phase == .done, !UsageHint.from(r).isEmpty {
                GroupBox("用途の目安") { UsageHints(hints: UsageHint.from(r)).padding(4) }
            }

            GroupBox("履歴") {
                Table(model.history, selection: $selection) {
                    TableColumn("日時") { r in Text(r.date.formatted(date: .numeric, time: .shortened)) }
                        .width(min: 110, ideal: 130)
                    TableColumn("計測先") { r in Text(r.engine == .apple ? "Apple" : "Cloudflare \(r.server ?? "")") }
                        .width(min: 90, ideal: 120)
                    TableColumn("下り") { r in Text(fmt(r.downMbps, digits: 0)).monospacedDigit() }.width(60)
                    TableColumn("上り") { r in Text(fmt(r.upMbps, digits: 0)).monospacedDigit() }.width(60)
                    TableColumn("応答") { r in Text(fmt(r.latencyMs)).monospacedDigit() }.width(55)
                    TableColumn("負荷時") { r in
                        Text([r.loadedDownLatencyMs, r.loadedUpLatencyMs].map { fmt($0, digits: 0) }.joined(separator: " / "))
                            .monospacedDigit()
                    }
                    .width(80)
                    TableColumn("Wi-Fi") { r in
                        Text(r.rssi.map { "\(r.ssid ?? "（名前不明）")　\(r.band ?? "") ch\(r.channel ?? 0)　\($0) dBm" } ?? "有線・不明")
                            .foregroundStyle(.secondary)
                    }
                    .width(min: 160, ideal: 260)
                }
                .contextMenu(forSelectionType: SpeedResult.ID.self) { ids in
                    Button("削除", role: .destructive) { model.deleteHistory(ids) }
                }
                .frame(height: 240)
            }
        }
        .padding()
        }
        .navigationTitle("速度テスト")
    }

    @ViewBuilder private var stagedDetails: some View {
        let sizes = { (upload: Bool) in model.stages.filter { $0.spec.upload == upload }.map(\.sizeLabel) }
        GroupBox("段階ごとの計測") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 18) {
                    RequestDots(direction: "下り", points: model.requestPoints.filter { $0.direction == "下り" },
                                sizes: sizes(false), result: model.current?.downMbps, color: .blue)
                    RequestDots(direction: "上り", points: model.requestPoints.filter { $0.direction == "上り" },
                                sizes: sizes(true), result: model.current?.upMbps, color: .purple)
                }
                StageTable(stages: model.stages)
                Text("1回ずつ大きさを上げて送受信し、1回にかかった時間から速度を出します。1回が1秒を超えたら、それより大きい段階は省きます。結果は10 ms 以上かかった回の上位10%の手前（90パーセンタイル）です。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(4)
        }
        GroupBox("応答時間の変化") {
            LatencyTimeline(points: model.latencyPoints).padding(4)
        }
    }

    private func fmt(_ v: Double?, digits: Int = 1) -> String {
        v.map { String(format: "%.\(digits)f", $0) } ?? "-"
    }

    /// Red when the delay under load is far above the idle one (bufferbloat).
    private func loadColor(_ loaded: Double?, base: Double?) -> Color {
        guard let loaded, let base, base > 0 else { return .primary }
        let added = loaded - base
        return added > 100 ? .red : added > 30 ? .orange : .green
    }
}

private struct SpeedFigure: View {
    let title: String
    let value: Double?
    let unit: String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value.map { String(format: $0 >= 100 ? "%.0f" : "%.1f", $0) } ?? "-")
                    .font(.system(size: 40, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(color)
                    .contentTransition(.numericText())
                Text(unit).font(.callout).foregroundStyle(.secondary)
            }
        }
        .frame(minWidth: 150, alignment: .leading)
    }
}
