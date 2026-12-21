import SwiftUI

struct VPNStatusView: View {
    @Environment(VPNStatusModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Button("調べ直す") { Task { await model.refresh() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.loading)
                    if model.loading { ProgressView().controlSize(.small) }
                    Spacer()
                    if let t = model.lastUpdate {
                        Text("更新 \(t.formatted(date: .omitted, time: .standard))").font(.caption).foregroundStyle(.secondary)
                    }
                }

                summary

                GroupBox("経路ごとの見え方（Cloudflare から見た接続）") {
                    Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                        GridRow {
                            Text("").gridColumnAlignment(.leading)
                            ForEach(model.traces) { Text($0.id).font(.headline) }
                        }
                        Divider().gridCellUnsizedAxes(.horizontal)
                        row("WARP") { t in
                            Text(t.warpText).foregroundStyle(t.warp == "off" ? Color.secondary : Color.orange).bold()
                        }
                        row("Zero Trust Gateway") { t in Text(t.gateway == "on" ? "オン" : t.gateway == "off" ? "オフ" : "-") }
                        row("出口の IP") { t in Text(t.ip ?? "-").monospaced().textSelection(.enabled) }
                        row("拠点（colo）") { t in Text(t.colo.map { "\($0)　\(TraceColoNames.name($0) ?? "")" } ?? "-") }
                        row("国") { t in Text(t.location ?? "-") }
                        row("HTTP") { t in Text(t.http ?? "-") }
                        row("TLS") { t in Text(t.tls ?? "-") }
                        row("鍵交換") { t in
                            HStack(spacing: 4) {
                                Text(t.kex ?? "-")
                                if t.postQuantum { Text("耐量子").font(.caption2.bold()).padding(.horizontal, 4).background(.green.opacity(0.2), in: Capsule()) }
                            }
                        }
                        row("SNI") { t in Text(t.sni == "encrypted" ? "暗号化（ECH）" : t.sni == "plaintext" ? "平文" : (t.sni ?? "-")) }
                        row("エラー") { t in Text(t.error ?? "").foregroundStyle(.red).font(.caption) }
                    }
                    .padding(6)
                }

                GroupBox("この Mac の VPN 設定") {
                    VStack(alignment: .leading, spacing: 6) {
                        if model.services.isEmpty {
                            Text("VPN の設定は見つかりませんでした").foregroundStyle(.secondary)
                        }
                        ForEach(model.services) { s in
                            HStack {
                                Circle().fill(s.connected ? Color.green : Color.secondary.opacity(0.4)).frame(width: 8, height: 8)
                                Text(s.name).bold()
                                Text(s.status).foregroundStyle(.secondary)
                                Spacer()
                                Text(s.kind).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }

                GroupBox("トンネルのインターフェース") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("既定の経路: \(model.defaultInterface ?? "-")").foregroundStyle(.secondary)
                        if model.tunnels.isEmpty {
                            Text("アドレスを持つトンネル（utun など）はありません").foregroundStyle(.secondary)
                        }
                        ForEach(model.tunnels) { t in
                            HStack(alignment: .firstTextBaseline) {
                                Text(t.name).monospaced().bold()
                                if t.name == model.defaultInterface {
                                    Text("既定の経路").font(.caption2.bold()).padding(.horizontal, 4).background(.blue.opacity(0.2), in: Capsule())
                                }
                                Text(t.addresses.joined(separator: "　")).monospaced().foregroundStyle(.secondary).textSelection(.enabled)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }

                if model.warpInstalled {
                    GroupBox("WARP アプリ") {
                        VStack(alignment: .leading, spacing: 4) {
                            if model.warpCLI.isEmpty {
                                Text("warp-cli が見つからないので、詳しい状態（トンネル方式など）は読めません").foregroundStyle(.secondary)
                            }
                            ForEach(model.warpCLI, id: \.self) { Text($0).font(.system(.callout, design: .monospaced)).textSelection(.enabled) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                    }
                }
            }
            .padding()
        }
        .navigationTitle("VPN・接続の状態")
        .task { if model.lastUpdate == nil { await model.refresh() } }
    }

    private var summary: some View {
        let warpOn = model.traces.contains { $0.warp == "on" || $0.warp == "plus" }
        let vpnOn = model.services.contains(where: \.connected)
        let v6 = model.traces.first { $0.id == "IPv6" }
        return HStack(spacing: 24) {
            badge("WARP", warpOn ? "オン" : "オフ", warpOn ? .orange : .secondary)
            badge("VPN", vpnOn ? "接続中" : "なし", vpnOn ? .green : .secondary)
            badge("IPv6", v6?.ip != nil ? "使える" : "使えない", v6?.ip != nil ? .green : .secondary)
        }
    }

    private func badge(_ title: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(size: 24, weight: .semibold, design: .rounded)).foregroundStyle(color)
        }
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: @escaping (TraceResult) -> Content) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            ForEach(model.traces) { t in content(t) }
        }
    }
}

/// Names for Cloudflare data centres that this Mac is likely to reach.
enum TraceColoNames {
    static let names: [String: String] = [
        "KIX": "大阪", "ITM": "大阪", "NRT": "東京", "HND": "東京", "FUK": "福岡", "OKA": "那覇",
        "CTS": "札幌", "NGO": "名古屋", "ICN": "ソウル", "TPE": "台北", "HKG": "香港", "SIN": "シンガポール",
        "LAX": "ロサンゼルス", "SJC": "サンノゼ", "SEA": "シアトル",
    ]
    static func name(_ code: String) -> String? { names[code.uppercased()] }
}
