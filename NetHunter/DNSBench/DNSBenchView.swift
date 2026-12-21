import SwiftUI
import Charts

struct DNSBenchView: View {
    @Environment(DNSBenchModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button(model.running ? "測っています…" : "比べる") { Task { await model.run() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.running)
                if model.running {
                    ProgressView(value: model.progress).frame(width: 160)
                }
                Spacer()
                if let t = model.lastRun {
                    Text("前回 \(t.formatted(date: .omitted, time: .standard))").font(.caption).foregroundStyle(.secondary)
                }
            }

            if model.rows.isEmpty {
                Text("今使っている DNS と、Cloudflare・Google・Quad9 などの公開 DNS に同じ名前（google.com など 10 件）を問い合わせて、答えが返るまでの時間を比べます。UDP 53 番と、暗号化された DoH（HTTPS）の両方を測ります。")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                if let s = model.summary {
                    Text(s).font(.title3.bold()).fixedSize(horizontal: false, vertical: true)
                }
                let measured = model.ranked.filter { $0.median != nil }
                if !measured.isEmpty {
                    Chart(measured) { row in
                        BarMark(x: .value("ms", row.median!), y: .value("DNS", label(row)))
                            .foregroundStyle(by: .value("方式", row.resolver.transport))
                            .annotation(position: .trailing) {
                                Text("\(Int(row.median!)) ms").font(.caption).monospacedDigit()
                            }
                    }
                    .chartForegroundStyleScale(domain: ["UDP 53", "DoH（暗号化）"], range: [Color.blue, Color.teal])
                    .chartXAxisLabel("中央値（ms）")
                    .frame(height: CGFloat(measured.count) * 24 + 40)
                }
                Table(model.ranked) {
                    TableColumn("DNS") { r in
                        HStack(spacing: 4) {
                            Text(r.resolver.name).bold()
                            if r.resolver.kind == .system { Text("いま").font(.caption2.bold()).padding(.horizontal, 4).background(.blue.opacity(0.2), in: Capsule()) }
                            if r.id == model.fastest?.id { Text("最速").font(.caption2.bold()).padding(.horizontal, 4).background(.green.opacity(0.25), in: Capsule()) }
                        }
                    }
                    .width(min: 120, ideal: 150)
                    TableColumn("方式") { r in Text(r.resolver.transport) }.width(90)
                    TableColumn("サーバー") { r in Text(r.server).monospaced().lineLimit(1).textSelection(.enabled) }
                        .width(min: 110, ideal: 170)
                    TableColumn("中央値") { r in ms(r.median) }.width(60)
                    TableColumn("平均") { r in ms(r.average) }.width(60)
                    TableColumn("初回") { r in ms(r.firstMs).help("最初の 1 回。DoH は接続を開く時間も含みます") }.width(60)
                    TableColumn("成功") { r in
                        if let why = r.unusable {
                            Text(why).foregroundStyle(.red).lineLimit(1).help(why)
                        } else if r.times.count + r.failures > 0 {
                            Text("\(r.times.count)/\(r.times.count + r.failures)").monospacedDigit()
                                .foregroundStyle(r.failures > 0 ? .orange : .primary)
                        } else if model.running {
                            ProgressView().controlSize(.mini)
                        }
                    }
                    .width(min: 60, ideal: 200)
                }
                Text("DNS を変えるときは システム設定 → ネットワーク → 使っている接続の「詳細」→ DNS で設定できます。DoH を使うには、ブラウザの「セキュア DNS」設定か、DoH の構成プロファイルを入れます。")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding()
        .navigationTitle("DNS 速度比べ")
    }

    private func label(_ row: DNSBenchRow) -> String {
        row.resolver.kind == .system ? "今の設定（\(row.server)）" : "\(row.resolver.name)・\(row.resolver.transport == "UDP 53" ? "UDP" : "DoH")"
    }

    private func ms(_ v: Double?) -> some View {
        Text(v.map { String(format: "%.0f", $0) } ?? "-").monospacedDigit()
            .foregroundStyle(v.map { $0 < 30 ? Color.primary : $0 < 80 ? .orange : .red } ?? .secondary)
    }
}
