import Charts
import SwiftUI

struct WiFiView: View {
    @Environment(WiFiModel.self) private var model
    @State private var band: WiFiBand = .ghz5
    @AppStorage("channelChartStyle") private var chartStyle = "hump"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !model.locationAllowed {
                    LocationBanner(denied: model.locationDenied) { model.requestLocation() }
                }
                HStack(alignment: .top, spacing: 16) {
                    CurrentCard(current: model.current)
                        .frame(width: 320)
                    SignalHistory(samples: model.history)
                }
                GroupBox {
                    VStack(alignment: .leading) {
                        HStack {
                            Text("チャンネルの混み具合").font(.headline)
                            Spacer()
                            Picker("", selection: $band) {
                                ForEach([WiFiBand.ghz24, .ghz5, .ghz6]) { Text($0.rawValue).tag($0) }
                            }
                            .pickerStyle(.segmented)
                            .frame(width: 260)
                            Picker("", selection: $chartStyle) {
                                Text("山").tag("hump")
                                Text("帯").tag("lanes")
                                Text("3D").tag("3d")
                            }
                            .pickerStyle(.segmented)
                            .frame(width: 150)
                        }
                        let inBand = model.networks.filter { $0.band == band }
                        switch chartStyle {
                        case "3d":
                            ChannelChart3D(networks: inBand, band: band)
                                .frame(height: 380)
                            Text("ドラッグで回転、スクロールで拡大。強いネットワークほど奥に並びます。")
                                .font(.caption).foregroundStyle(.secondary)
                        case "lanes":
                            ChannelLanes(networks: inBand, band: band)
                            Text("1行に1つのネットワーク。横棒が使っているチャンネルの範囲、色が電波の強さ（緑 -60 以上・黄・橙・赤 -80 未満）です。")
                                .font(.caption).foregroundStyle(.secondary)
                        default:
                            ChannelChart(networks: inBand, band: band)
                                .frame(height: 280)
                            Text("山にマウスを乗せると、名前・強さ・チャンネルが出ます。灰色は非公開のネットワークです。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                NetworkTable()
            }
            .padding()
        }
        .navigationTitle("Wi-Fi")
        .onAppear {
            if model.current.band != .unknown { band = model.current.band }
        }
    }
}

private struct LocationBanner: View {
    let denied: Bool
    let request: () -> Void

    var body: some View {
        HStack {
            Image(systemName: "location.slash").foregroundStyle(.orange)
            Text(denied
                 ? "位置情報が許可されていないので、ネットワーク名（SSID）と BSSID が出ません。システム設定 › プライバシーとセキュリティ › 位置情報サービス で Net Hunter をオンにしてください。"
                 : "ネットワーク名（SSID）を表示するには、位置情報の許可が要ります。")
                .font(.callout)
            Spacer()
            if denied {
                Button("設定を開く") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")!)
                }
            } else {
                Button("許可する", action: request)
            }
        }
        .padding(10)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }
}

func rssiColor(_ rssi: Int) -> Color {
    switch rssi {
    case -60...0: .green
    case -70 ..< -60: .yellow
    case -80 ..< -70: .orange
    default: .red
    }
}

private struct CurrentCard: View {
    let current: CurrentWiFi

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: current.connected ? "wifi" : "wifi.slash")
                        .font(.title2)
                        .foregroundStyle(current.connected ? rssiColor(current.rssi) : .secondary)
                    VStack(alignment: .leading) {
                        Text(current.ssid ?? (current.connected ? "（SSID 不明）" : "未接続")).font(.title3.bold())
                        Text(current.bssid ?? "BSSID 不明").font(.caption).foregroundStyle(.secondary).monospaced()
                    }
                }
                if current.connected {
                    HStack(spacing: 18) {
                        BigValue(title: "RSSI", value: "\(current.rssi)", unit: "dBm", color: rssiColor(current.rssi))
                        BigValue(title: "ノイズ", value: "\(current.noise)", unit: "dBm", color: .secondary)
                        BigValue(title: "SNR", value: "\(current.snr)", unit: "dB", color: current.snr >= 25 ? .green : .orange)
                    }
                    Divider()
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                        row("帯域", "\(current.band.rawValue)　ch \(current.channel)　\(current.widthMHz) MHz")
                        row("規格", current.phy)
                        row("リンク速度", String(format: "%.0f Mbps", current.txRate))
                        row("送信出力", "\(current.txPower) mW")
                        row("セキュリティ", current.security)
                        row("国コード", current.countryCode ?? "-")
                        row("インターフェース", "\(current.interfaceName)　\(current.macAddress ?? "")")
                    }
                    .font(.callout)
                } else {
                    Text(current.powerOn ? "Wi-Fi はオンですが、どこにもつながっていません。" : "Wi-Fi がオフです。")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled)
        }
    }
}

private struct BigValue: View {
    let title: String
    let value: String
    let unit: String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value).font(.system(size: 28, weight: .semibold, design: .rounded)).foregroundStyle(color)
                Text(unit).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct SignalHistory: View {
    let samples: [WiFiSample]
    @State private var showRate = false

    var body: some View {
        GroupBox {
            VStack(alignment: .leading) {
                HStack {
                    Text(showRate ? "リンク速度の変化" : "電波の強さの変化").font(.headline)
                    Spacer()
                    Picker("", selection: $showRate) {
                        Text("RSSI・ノイズ").tag(false)
                        Text("リンク速度").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 220)
                }
                Chart {
                    if showRate {
                        ForEach(samples) { s in
                            LineMark(x: .value("時刻", s.time), y: .value("Mbps", s.txRate))
                                .foregroundStyle(by: .value("項目", "リンク速度"))
                        }
                    } else {
                        ForEach(samples) { s in
                            LineMark(x: .value("時刻", s.time), y: .value("dBm", s.rssi))
                                .foregroundStyle(by: .value("項目", "RSSI"))
                            LineMark(x: .value("時刻", s.time), y: .value("dBm", s.noise))
                                .foregroundStyle(by: .value("項目", "ノイズ"))
                        }
                    }
                }
                .chartForegroundStyleScale(domain: showRate ? ["リンク速度"] : ["RSSI", "ノイズ"],
                                           range: showRate ? [Color.blue] : [Color.green, Color.gray])
                .chartYScale(domain: showRate ? .automatic(includesZero: true) : .automatic(includesZero: false))
                .frame(minHeight: 230)
                Text("1秒ごと、直近10分").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct NetworkTable: View {
    @Environment(WiFiModel.self) private var model
    @State private var sortOrder = [KeyPathComparator(\NearbyNetwork.rssi, order: .reverse)]

    var body: some View {
        @Bindable var model = model
        GroupBox {
            VStack(alignment: .leading) {
                HStack {
                    Text("周りの Wi-Fi（\(model.networks.count)）").font(.headline)
                    if model.scanning { ProgressView().controlSize(.small) }
                    Spacer()
                    if let error = model.scanError {
                        Text(error).font(.caption).foregroundStyle(.red)
                    } else if let last = model.lastScan {
                        Text("最終スキャン \(last.formatted(date: .omitted, time: .standard))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Toggle("10秒ごとに自動", isOn: $model.autoScan).toggleStyle(.checkbox)
                    Button("スキャン") { Task { await model.scan() } }
                        .disabled(model.scanning)
                }
                Table(model.networks.sorted(using: sortOrder), sortOrder: $sortOrder) {
                    TableColumn("SSID", value: \.displayName) { n in
                        HStack(spacing: 4) {
                            if n.isCurrent { Image(systemName: "checkmark.circle.fill").foregroundStyle(.blue) }
                            Text(n.displayName).fontWeight(n.isCurrent ? .bold : .regular)
                                .foregroundStyle(n.isHidden ? .secondary : .primary)
                            if let same = n.sameDeviceAs {
                                Text("← \(same) と同じ機器").font(.caption).foregroundStyle(.orange)
                            }
                        }
                        .help(n.isHidden
                              ? "SSID を出していないネットワークです。macOS では本当の名前は読めません。BSSID が近い公開ネットワークがあれば、同じ機器が出していると推測して表示します。"
                              : "")
                    }
                    .width(min: 140, ideal: 240)
                    TableColumn("RSSI", value: \.rssi) { n in
                        HStack(spacing: 6) {
                            SignalBar(rssi: n.rssi)
                            Text("\(n.rssi) dBm").monospacedDigit()
                        }
                    }
                    .width(min: 120, ideal: 140)
                    TableColumn("帯域", value: \.band.rawValue).width(60)
                    TableColumn("ch", value: \.channel) { n in Text("\(n.channel)").monospacedDigit() }.width(40)
                    TableColumn("幅", value: \.widthMHz) { n in Text("\(n.widthMHz) MHz") }.width(70)
                    TableColumn("セキュリティ", value: \.security).width(min: 80, ideal: 110)
                    TableColumn("メーカー") { n in
                        Text(n.vendor ?? "-").foregroundStyle(n.vendor == nil ? .secondary : .primary)
                    }
                    .width(min: 80, ideal: 140)
                    TableColumn("BSSID") { n in Text(n.bssid ?? "-").monospaced().foregroundStyle(.secondary) }
                        .width(min: 120, ideal: 140)
                }
                .frame(minHeight: 260)
            }
        }
    }
}

struct SignalBar: View {
    let rssi: Int

    var body: some View {
        let level = max(0, min(1, Double(rssi + 95) / 60))
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(rssiColor(rssi)).frame(width: geo.size.width * level)
            }
        }
        .frame(width: 44, height: 6)
    }
}
