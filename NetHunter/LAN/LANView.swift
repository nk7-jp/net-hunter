import SwiftUI

struct LANView: View {
    @Environment(LANScanner.self) private var scanner
    @State private var sortOrder = [KeyPathComparator(\LANDevice.ipValue)]
    @State private var selection: LANDevice.ID?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button(scanner.scanning ? "調べています…" : "スキャン") { Task { await scanner.scan() } }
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

            Table(scanner.devices.sorted(using: sortOrder), selection: $selection, sortOrder: $sortOrder) {
                TableColumn("IP アドレス", value: \.ipValue) { d in
                    HStack(spacing: 4) {
                        Text(d.ip).monospaced()
                        if d.isSelf { Tag(text: "この Mac", color: .blue) }
                        if d.isGateway { Tag(text: "ルーター", color: .green) }
                    }
                }
                .width(min: 150, ideal: 190)
                TableColumn("名前", value: \.hostnameSort) { d in
                    Text(d.hostname ?? "-").foregroundStyle(d.hostname == nil ? .secondary : .primary)
                }
                .width(min: 120, ideal: 200)
                TableColumn("メーカー", value: \.vendorSort) { d in
                    if d.isRandomMAC {
                        Text("ランダム MAC（スマホ・PC など）").foregroundStyle(.secondary)
                    } else {
                        Text(d.vendor ?? "-").foregroundStyle(d.vendor == nil ? .secondary : .primary)
                    }
                }
                .width(min: 120, ideal: 220)
                TableColumn("MAC アドレス", value: \.macSort) { d in
                    Text(d.mac ?? "-").monospaced().foregroundStyle(.secondary)
                }
                .width(min: 130, ideal: 150)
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
                                           description: Text("各アドレスに ping を1回ずつ送り、ARP テーブルから MAC アドレスを読みます。ping に答えない機器も、たいてい MAC アドレスで見つかります。"))
                }
            }
        }
        .padding()
        .navigationTitle("LAN の機器")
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
}
