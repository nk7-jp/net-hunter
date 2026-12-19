import Charts
import SwiftUI

struct PingView: View {
    @Environment(PingModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("ホスト名または IP アドレス", text: $model.host)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 280)
                    .onSubmit { model.start() }
                Menu("よく使う") {
                    if let gw = model.gateway {
                        Button("ルーター（\(gw)）") { model.host = gw; model.start() }
                    }
                    Button("Cloudflare（1.1.1.1）") { model.host = "1.1.1.1"; model.start() }
                    Button("Google（8.8.8.8）") { model.host = "8.8.8.8"; model.start() }
                    Button("google.com") { model.host = "google.com"; model.start() }
                    Button("nk7.jp") { model.host = "nk7.jp"; model.start() }
                }
                .fixedSize()
                Picker("間隔", selection: $model.interval) {
                    Text("1 秒").tag(1.0)
                    Text("0.5 秒").tag(0.5)
                    Text("0.2 秒").tag(0.2)
                }
                .fixedSize()
                .disabled(model.running)
                Button(model.running ? "停止" : "開始") {
                    model.running ? model.stop() : model.start()
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                Spacer()
                if let ip = model.resolvedAddress { Text(ip).monospaced().foregroundStyle(.secondary) }
            }

            HStack(spacing: 22) {
                Stat(title: "最新", value: model.lastMs.map { String(format: "%.1f", $0) } ?? (model.samples.isEmpty ? "-" : "×"), unit: "ms")
                Stat(title: "平均", value: fmt(model.avgMs), unit: "ms")
                Stat(title: "最小", value: fmt(model.minMs), unit: "ms")
                Stat(title: "最大", value: fmt(model.maxMs), unit: "ms")
                Stat(title: "ジッター", value: fmt(model.jitterMs), unit: "ms")
                Stat(title: "損失", value: String(format: "%.1f", model.lossPercent), unit: "%",
                     color: model.lossPercent > 0 ? .red : .primary)
                Stat(title: "送信", value: "\(model.sent)", unit: "回")
            }

            GroupBox {
                Chart {
                    ForEach(model.samples) { s in
                        if let ms = s.ms {
                            LineMark(x: .value("回", s.id), y: .value("ms", ms))
                                .interpolationMethod(.linear)
                            PointMark(x: .value("回", s.id), y: .value("ms", ms))
                                .symbolSize(10)
                        } else {
                            RuleMark(x: .value("回", s.id))
                                .foregroundStyle(.red.opacity(0.6))
                        }
                    }
                    if let avg = model.avgMs {
                        RuleMark(y: .value("平均", avg))
                            .foregroundStyle(.orange)
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            .annotation(position: .top, alignment: .leading) {
                                Text("平均 \(String(format: "%.1f", avg)) ms").font(.caption2).foregroundStyle(.orange)
                            }
                    }
                }
                .chartXAxisLabel("icmp_seq")
                .chartYAxisLabel("応答時間（ms）")
                .frame(minHeight: 260)
            }

            GroupBox("出力") {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(Array(model.log.enumerated()), id: \.offset) { i, line in
                                Text(line).font(.system(.caption, design: .monospaced)).id(i)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                    }
                    .onChange(of: model.log.count) { _, n in proxy.scrollTo(n - 1, anchor: .bottom) }
                }
                .frame(minHeight: 120)
            }
        }
        .padding()
        .navigationTitle("Ping")
    }

    private func fmt(_ v: Double?) -> String { v.map { String(format: "%.1f", $0) } ?? "-" }
}

struct Stat: View {
    let title: String
    let value: String
    let unit: String
    var color: Color = .primary

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value).font(.system(size: 22, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(color)
                Text(unit).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
