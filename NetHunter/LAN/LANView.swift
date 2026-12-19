import SwiftUI

struct LANView: View {
    @Environment(LANScanner.self) private var scanner
    @Environment(WiFiModel.self) private var wifi
    @State private var sortOrder = [KeyPathComparator(\LANDevice.ipValue)]
    @State private var selection: LANDevice.ID?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button(scanner.scanning ? "調べています…" : "スキャン") { Task { await scanner.scan(currentBSSID: wifi.current.bssid) } }
                    .buttonStyle(.borderedProminent)
                    .disabled(scanner.scanning)
                if scanner.scanning {
                    ProgressView(value: scanner.progress).frame(width: 160)
                }
                if !scanner.subnet.isEmpty {
                    Text("\(scanner.interface)　\(scanner.subnet)　\(scanner.devices.count) 台")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let last = scanner.lastScan {
                    Text("最終スキャン \(last.formatted(date: .omitted, time: .standard))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let message = scanner.message {
                Text(message).font(.callout).foregroundStyle(.orange)
            }

            HSplitView {
            Table(scanner.devices.sorted(using: sortOrder), selection: $selection, sortOrder: $sortOrder) {
                TableColumn("IP アドレス", value: \.ipValue) { d in
                    HStack(spacing: 4) {
                        Text(d.ip).monospaced()
                        if d.isSelf { Tag(text: "この Mac", color: .blue) }
                        if d.isGateway { Tag(text: "ルーター", color: .green) }
                    }
                }
                .width(min: 140, ideal: 165)
                TableColumn("名前", value: \.hostnameSort) { d in
                    Text(d.hostname ?? "-").foregroundStyle(d.hostname == nil ? .secondary : .primary)
                }
                .width(min: 100, ideal: 150)
                TableColumn("正体（推測）", value: \.guessSort) { d in
                    Text(d.guess ?? (d.openPorts == nil && scanner.scanning ? "調べています…" : "-"))
                        .foregroundStyle(d.guess == nil ? .secondary : .primary)
                        .help(d.guess ?? "")
                }
                .width(min: 130, ideal: 200)
                TableColumn("メーカー", value: \.vendorSort) { d in
                    if d.isRandomMAC {
                        Text("ランダム MAC（スマホ・PC など）").foregroundStyle(.secondary)
                    } else {
                        Text(d.vendor ?? "-").foregroundStyle(d.vendor == nil ? .secondary : .primary)
                    }
                }
                .width(min: 100, ideal: 150)
                TableColumn("MAC アドレス", value: \.macSort) { d in
                    Text(d.mac ?? "-").monospaced().foregroundStyle(.secondary)
                }
                .width(min: 120, ideal: 135)
                TableColumn("応答", value: \.latencySort) { d in
                    Text(d.latencyMs.map { String(format: "%.1f ms", $0) } ?? "ping なし")
                        .monospacedDigit()
                        .foregroundStyle(d.latencyMs == nil ? .secondary : .primary)
                }
                .width(70)
            }
            .contextMenu(forSelectionType: LANDevice.ID.self) { ids in
                if let ip = ids.first {
                    Button("IP アドレスをコピー") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(ip, forType: .string)
                    }
                    Button("ブラウザで開く（http://\(ip)）") {
                        if let url = URL(string: "http://\(ip)") { NSWorkspace.shared.open(url) }
                    }
                }
            }
            .overlay {
                if scanner.devices.isEmpty && !scanner.scanning {
                    ContentUnavailableView("「スキャン」を押すと、同じネットワークの機器を探します",
                                           systemImage: "network",
                                           description: Text("各アドレスに ping を1回ずつ送り、ARP テーブルから MAC アドレスを読みます。そのあと Bonjour の名乗りと開いているポートから、機器の正体を推測します。行を選ぶと詳しい内容が出ます。"))
                }
            }
            if let id = selection, let device = scanner.devices.first(where: { $0.id == id }) {
                DeviceDetail(device: device)
                    .frame(minWidth: 260, idealWidth: 300, maxWidth: 380)
            }
            }
        }
        .padding()
        .navigationTitle("LAN の機器")
    }
}

private struct DeviceDetail: View {
    let device: LANDevice

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(device.hostname ?? device.ip).font(.title3.bold()).textSelection(.enabled)
                    Text(device.guess ?? "正体はわかりませんでした").foregroundStyle(.secondary)
                }
                section("基本") {
                    item("IP", device.ip)
                    item("MAC", device.mac ?? "-")
                    item("メーカー", device.isRandomMAC ? "ランダム MAC（本当のメーカーは隠されています）" : (device.vendor ?? "-"))
                    if let host = device.bonjour?.hostName { item("ホスト名", host) }
                }
                if let b = device.bonjour {
                    section("Bonjour で名乗っている内容") {
                        item("名前", b.names.joined(separator: "、"))
                        item("サービス", b.types.sorted().joined(separator: " "))
                        ForEach(b.txt.keys.sorted().filter { Self.usefulTXT.contains($0) }, id: \.self) { key in
                            item(key, b.txt[key] ?? "")
                        }
                    }
                }
                section("開いているポート") {
                    if let ports = device.openPorts {
                        if ports.isEmpty {
                            Text("よく使うポートはどれも閉じています").foregroundStyle(.secondary)
                        }
                        ForEach(ports, id: \.self) { port in
                            item("\(port)", DeviceProbe.portName(port))
                        }
                    } else {
                        Text("まだ調べていません").foregroundStyle(.secondary)
                    }
                }
                if let title = device.webTitle {
                    section("Web の管理画面") {
                        Text(title).textSelection(.enabled)
                        Button("ブラウザで開く") {
                            if let url = URL(string: "http://\(device.ip)") { NSWorkspace.shared.open(url) }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
        }
    }

    static let usefulTXT: Set<String> = ["fn", "md", "ty", "model", "am", "product", "manufacturer", "usb_mfg", "usb_mdl", "note", "adminurl", "vendor", "deviceid", "osxvers", "rpmd"]

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.bold()).foregroundStyle(.secondary)
            content()
        }
    }

    private func item(_ key: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(key).foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
            Text(value).textSelection(.enabled)
        }
        .font(.callout)
    }
}

private struct Tag: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption2.bold())
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color)
    }
}

extension LANDevice {
    var hostnameSort: String { hostname ?? "\u{10FFFF}" }
    var vendorSort: String { isRandomMAC ? "\u{10FFFE}" : (vendor ?? "\u{10FFFF}") }
    var macSort: String { mac ?? "" }
    var latencySort: Double { latencyMs ?? .infinity }
    var guessSort: String { guess ?? "\u{10FFFF}" }
}
