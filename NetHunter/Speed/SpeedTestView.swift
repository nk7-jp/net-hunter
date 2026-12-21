import Charts
import SwiftUI

struct SpeedTestView: View {
    @Environment(SpeedTestModel.self) private var model
    @Environment(WiFiModel.self) private var wifi
    @State private var selection = Set<SpeedResult.ID>()

    enum Detail: String, CaseIterable, Identifiable {
        case stages = "段階ごと", latency = "応答時間", server = "接続先", usage = "用途の目安", history = "履歴"
        var id: String { rawValue }
    }
    @State private var detail: Detail = .stages

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 12) {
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
                    .lineLimit(1)
                Spacer()
                Text("1回で数百 MB 使うことがあります")
                    .font(.caption).foregroundStyle(.secondary)
            }

            // The results stay at the top; each one opens the matching detail below.
            HStack(alignment: .top, spacing: 10) {
                tile(.stages) {
                    SpeedFigure(title: "下り", value: model.phase == .download ? model.liveMbps : model.current?.downMbps, unit: "Mbps", color: .blue)
                }
                tile(.stages) {
                    SpeedFigure(title: "上り", value: model.phase == .upload ? model.liveMbps : model.current?.upMbps, unit: "Mbps", color: .purple)
                }
                tile(.latency) {
                    HStack(spacing: 18) {
                        Stat(title: "応答時間", value: fmt(model.current?.latencyMs), unit: "ms")
                        Stat(title: "ジッター", value: fmt(model.current?.jitterMs), unit: "ms")
                        Stat(title: "下り中", value: fmt(model.current?.loadedDownLatencyMs, digits: 0), unit: "ms",
                             color: loadColor(model.current?.loadedDownLatencyMs, base: model.current?.latencyMs))
                        Stat(title: "上り中", value: fmt(model.current?.loadedUpLatencyMs, digits: 0), unit: "ms",
                             color: loadColor(model.current?.loadedUpLatencyMs, base: model.current?.latencyMs))
                    }
                }
                tile(.server) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("接続先").font(.caption).foregroundStyle(.secondary)
                        Text(model.serverInfo?.place?.city ?? model.current?.server ?? "-").font(.title3.bold())
                        if let r = model.current, r.rssi != nil {
                            Text("\(r.ssid ?? "（名前不明）")\n\(r.band ?? "") ch \(r.channel ?? 0)　\(r.rssi ?? 0) dBm")
                                .font(.caption).foregroundStyle(.secondary).fixedSize()
                        }
                    }
                }
            }

            Picker("", selection: $detail) {
                ForEach(Detail.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    switch detail {
                    case .stages:
                        if model.engine == .staged && !model.stages.isEmpty {
                            stagedDetails
                        } else if !model.points.isEmpty {
                            throughputChart
                        } else {
                            placeholder("「計測する」を押すと、ここに段階ごとの結果が出ます。")
                        }
                    case .latency:
                        if model.latencyPoints.isEmpty {
                            placeholder("段階式で測ると、待機中・下り中・上り中の応答時間の変化が出ます。")
                        } else {
                            LatencyTimeline(points: model.latencyPoints).frame(height: 260)
                            Text("待機中に比べて下り中・上り中の応答時間が大きく伸びるほど、混雑時に通話やゲームが遅れやすい回線です。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    case .server:
                        if let info = model.serverInfo {
                            ServerLocationPanel(info: info)
                        } else {
                            placeholder("計測すると、Cloudflare のどの拠点につながったかが出ます。")
                        }
                    case .usage:
                        if let r = model.current, model.phase == .done, !UsageHint.from(r).isEmpty {
                            UsageHints(hints: UsageHint.from(r))
                        } else {
                            placeholder("計測が終わると、動画・ゲーム・ビデオ通話の目安が出ます。")
                        }
                    case .history:
                        historyTable.frame(height: 360)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }
        }
        .padding()
        .navigationTitle("速度テスト")
    }

    private func tile<Content: View>(_ target: Detail, @ViewBuilder _ content: () -> Content) -> some View {
        Button { detail = target } label: {
            content()
                .padding(10)
                .frame(maxHeight: .infinity, alignment: .topLeading)
                .background(detail == target ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.06),
                            in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(detail == target ? Color.accentColor.opacity(0.5) : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func placeholder(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 120)
    }

    private var throughputChart: some View {
        Chart(model.points) { p in
            LineMark(x: .value("秒", p.seconds), y: .value("Mbps", p.mbps))
                .foregroundStyle(by: .value("向き", p.direction))
                .interpolationMethod(.monotone)
        }
        .chartForegroundStyleScale(domain: ["下り", "上り"], range: [Color.blue, Color.purple])
        .chartXAxisLabel("秒")
        .chartYAxisLabel("Mbps")
        .frame(height: 240)
    }

    private var historyTable: some View {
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
    }

    @ViewBuilder private var stagedDetails: some View {
        let sizes = { (upload: Bool) in model.stages.filter { $0.spec.upload == upload }.map(\.sizeLabel) }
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
