import SwiftUI
import AppKit

struct IPInfoView: View {
    @Environment(IPInfoModel.self) private var model
    @Environment(WiFiModel.self) private var wifi

    var body: some View {
        let s = model.snapshot
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Button("調べ直す") { Task { await model.refresh() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.loading)
                    Button("全部コピー") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(model.text, forType: .string)
                    }
                    .disabled(model.lastUpdate == nil)
                    if model.loading { ProgressView().controlSize(.small) }
                    Spacer()
                    if let t = model.lastUpdate {
                        Text("更新 \(t.formatted(date: .omitted, time: .standard))").font(.caption).foregroundStyle(.secondary)
                    }
                }

                if model.lastUpdate == nil && !model.loading {
                    Text("「調べ直す」を押すと、いまの接続の設定を集めます。").foregroundStyle(.secondary)
                }

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 16, alignment: .top)], alignment: .leading, spacing: 16) {
                    InfoBox(title: "外から見た自分", symbol: "globe") {
                        InfoRow("IPv4", s.external4.ip ?? s.external4.error ?? "-", mono: true)
                        InfoRow("IPv6", s.external6.ip ?? s.external6.error ?? "-", mono: true)
                        if let n = s.external4.network ?? s.external6.network {
                            GridRow {
                                Text("ネットワーク").foregroundStyle(.secondary)
                                HStack(spacing: 6) {
                                    Link("AS\(n.asn)", destination: URL(string: "https://radar.cloudflare.com/as\(n.asn)")!)
                                    Text(n.name).lineLimit(2).textSelection(.enabled)
                                }
                            }
                        }
                        if let colo = s.external4.colo ?? s.external6.colo {
                            InfoRow("Cloudflare 拠点", "\(colo)　\(TraceColoNames.name(colo) ?? "")")
                        }
                        if let nat = s.behindNAT {
                            InfoRow("NAT", nat ? "あり（ルーターが外向きの IP を持っています）" : "なし（この Mac が直接グローバル IP を持っています）")
                        }
                    }

                    InfoBox(title: "この Mac", symbol: "laptopcomputer") {
                        InfoRow("接続", [s.serviceName, s.interface].compactMap { $0 }.joined(separator: "（") + (s.serviceName != nil && s.interface != nil ? "）" : ""))
                        if wifi.current.connected, s.interface == wifi.current.interfaceName {
                            InfoRow("Wi-Fi", wifi.current.ssid ?? "（名前不明）")
                        }
                        InfoRow("IPv4", s.ipv4.map { "\($0) / \(s.prefixLength ?? 0)" } ?? "-", mono: true)
                        InfoRow("サブネットマスク", s.subnetMask ?? "-", mono: true)
                        InfoRow("MAC", (s.macAddress ?? "-") + (s.macIsPrivate ? "（プライベートアドレス）" : ""), mono: true)
                        InfoRow("MTU", s.mtu.map { "\($0) バイト" + ($0 < 1500 ? "（小さめ）" : "") } ?? "-")
                        if let m = s.media { InfoRow("リンク", m) }
                    }

                    InfoBox(title: "ルーター・DHCP", symbol: "wifi.router") {
                        InfoRow("ルーター", s.router ?? "-", mono: true)
                        if let mac = s.routerMAC {
                            InfoRow("ルーターの MAC", mac + (VendorDatabase.shared.lookup(mac).map { "（\($0)）" } ?? ""), mono: true)
                        }
                        InfoRow("アドレスの決め方", s.dhcp == true ? "自動（DHCP）" : s.dhcp == false ? "手動" : "-")
                        if let d = s.dhcpServer { InfoRow("DHCP サーバー", d, mono: true) }
                        if let l = s.leaseSeconds { InfoRow("リース期間", Self.duration(l)) }
                    }

                    InfoBox(title: "IPv6", symbol: "6.circle") {
                        if s.ipv6.isEmpty { InfoRow("状態", "IPv6 のアドレスはありません") }
                        ForEach(s.ipv6) { e in
                            InfoRow(e.kind, e.address + (e.prefixLength.map { " /\($0)" } ?? ""), mono: true)
                        }
                        InfoRow("IPv6 ルーター", s.ipv6Router ?? "-", mono: true)
                        InfoRow("インターネット", s.external6.ip != nil ? "IPv6 でつながります" : "IPv6 ではつながりません")
                    }

                    InfoBox(title: "DNS", symbol: "magnifyingglass") {
                        ForEach(Array(s.dnsServers.enumerated()), id: \.offset) { i, server in
                            InfoRow(i == 0 ? "使っているサーバー" : "", server, mono: true)
                        }
                        if s.dnsServers.isEmpty { InfoRow("使っているサーバー", "-") }
                        InfoRow("設定", s.dnsManual.isEmpty ? "自動（ルーターや DHCP から）" : "手動：" + s.dnsManual.joined(separator: ", "))
                        if !s.searchDomains.isEmpty { InfoRow("検索ドメイン", s.searchDomains.joined(separator: ", ")) }
                    }

                    InfoBox(title: "プロキシ", symbol: "arrow.triangle.branch") {
                        if s.proxies.isEmpty { InfoRow("状態", "使っていません") }
                        ForEach(s.proxies, id: \.self) { p in
                            let parts = p.split(separator: " ", maxSplits: 1).map(String.init)
                            InfoRow(parts.first ?? "", parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : "", mono: true)
                        }
                    }
                }
            }
            .padding()
        }
        .navigationTitle("自分の IP・DNS 設定")
        .task { if model.lastUpdate == nil { await model.refresh() } }
    }

    static func duration(_ seconds: Int) -> String {
        if seconds >= 86_400 && seconds % 3600 == 0 { return "\(seconds / 3600) 時間" }
        if seconds >= 3600 { return String(format: "%.1f 時間", Double(seconds) / 3600) }
        return "\(seconds / 60) 分"
    }
}

/// A titled box holding a two-column grid of rows.
struct InfoBox<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder let content: Content

    var body: some View {
        GroupBox {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
        } label: {
            Label(title, systemImage: symbol).font(.headline)
        }
    }
}

struct InfoRow: View {
    let label: String
    let value: String
    var mono = false

    init(_ label: String, _ value: String, mono: Bool = false) {
        self.label = label
        self.value = value
        self.mono = mono
    }

    var body: some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary).gridColumnAlignment(.leading)
            Text(value)
                .font(mono ? .body.monospaced() : .body)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
