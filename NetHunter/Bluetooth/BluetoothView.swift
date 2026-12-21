import SwiftUI

struct BluetoothView: View {
    @Environment(BluetoothModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                if model.scanning {
                    Button("止める") { model.stopScan() }
                    ProgressView().controlSize(.small)
                    Text("周りを探しています（30 秒）").foregroundStyle(.secondary)
                } else {
                    Button("周りを探す") { model.startScan() }.buttonStyle(.borderedProminent)
                }
                Button("消去") { model.clear() }.disabled(model.devices.isEmpty || model.scanning)
                Spacer()
                Button("登録済みを読み直す") { Task { await model.loadPaired() } }
                    .disabled(model.loadingPaired)
            }
            if let s = model.stateText { Text(s).foregroundStyle(.orange) }

            HSplitView {
                pairedPane
                    .frame(minWidth: 260, idealWidth: 320, maxWidth: 420)
                nearbyPane
                    .frame(minWidth: 420)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationTitle("Bluetooth")
        .task { if model.paired.isEmpty { await model.loadPaired() } }
    }

    private var pairedPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("この Mac に登録した機器").font(.headline)
                if model.loadingPaired && model.paired.isEmpty { ProgressView().controlSize(.small) }
                if !model.loadingPaired && model.paired.isEmpty { Text("登録された機器はありません").foregroundStyle(.secondary) }
                ForEach(model.paired) { p in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Circle().fill(p.connected ? Color.green : Color.secondary.opacity(0.4)).frame(width: 8, height: 8)
                            Text(p.name).bold().lineLimit(1)
                            Spacer()
                            if let t = p.type { Text(t).font(.caption).foregroundStyle(.secondary) }
                        }
                        if !p.battery.isEmpty {
                            HStack(spacing: 10) {
                                Image(systemName: "battery.75percent").foregroundStyle(.secondary)
                                ForEach(p.battery, id: \.0) { b in Text("\(b.0) \(b.1)").monospacedDigit() }
                            }
                            .font(.callout)
                        }
                        HStack(spacing: 10) {
                            if let a = p.address { Text(a).monospaced() }
                            if let f = p.firmware { Text("FW \(f)") }
                            if let r = p.rssi { Text("\(r) dBm") }
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(8)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
                }
                if model.controller.chipset != nil || model.controller.address != nil {
                    Text("この Mac の Bluetooth").font(.headline).padding(.top, 6)
                    Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 3) {
                        if let v = model.controller.state { GridRow { Text("状態").foregroundStyle(.secondary); Text(v) } }
                        if let v = model.controller.chipset { GridRow { Text("チップ").foregroundStyle(.secondary); Text(v) } }
                        if let v = model.controller.firmware { GridRow { Text("ファームウェア").foregroundStyle(.secondary); Text(v) } }
                        if let v = model.controller.address { GridRow { Text("アドレス").foregroundStyle(.secondary); Text(v).monospaced() } }
                    }
                    .font(.callout)
                }
            }
            .padding(.trailing, 8)
        }
    }

    private var nearbyPane: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("周りの BLE 機器").font(.headline)
                Text("\(model.devices.count) 台").foregroundStyle(.secondary)
            }
            if model.devices.isEmpty {
                Text("「周りを探す」を押すと、近くで電波を出している Bluetooth LE 機器（イヤホン・時計・タグ・スマホなど）を表示します。iPhone などは名前を出さず、数分ごとに ID が変わるため、同じ機器が何台にも見えることがあります。")
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                TimelineView(.periodic(from: .now, by: 2)) { context in
                    Table(model.sortedDevices) {
                        TableColumn("名前") { d in
                            Text(d.name ?? "（名前なし）").foregroundStyle(d.name == nil ? .secondary : .primary).lineLimit(1)
                        }
                        .width(min: 120, ideal: 170)
                        TableColumn("種類") { d in Text(d.kind ?? "").lineLimit(1).help(d.kind ?? "") }
                            .width(min: 100, ideal: 170)
                        TableColumn("メーカー") { d in Text(d.company ?? "").lineLimit(1) }
                            .width(min: 70, ideal: 110)
                        TableColumn("電波") { d in
                            HStack(spacing: 6) {
                                BLESignalBar(rssi: d.rssi).frame(width: 40, height: 6)
                                Text("\(d.rssi)").monospacedDigit()
                            }
                            .opacity(context.date.timeIntervalSince(d.lastSeen) > 10 ? 0.4 : 1)
                        }
                        .width(90)
                        TableColumn("距離の目安") { d in Text(distance(d)).foregroundStyle(.secondary) }
                            .width(70)
                        TableColumn("サービス") { d in
                            Text(d.services.joined(separator: ", ")).font(.caption.monospaced()).lineLimit(1)
                                .foregroundStyle(.secondary).help(d.services.joined(separator: "\n"))
                        }
                        .width(min: 60, ideal: 120)
                    }
                }
            }
        }
        .padding(.leading, 8)
    }

    /// A rough guess from signal strength (assumes about -59 dBm at 1 m).
    private func distance(_ d: BLEDevice) -> String {
        let ref = Double(d.txPower.map { $0 - 41 } ?? -59)
        let meters = pow(10, (ref - Double(d.rssi)) / 20)
        if meters < 1 { return "すぐ近く" }
        if meters < 3 { return "1〜3 m" }
        if meters < 10 { return "3〜10 m" }
        return "10 m 以上"
    }
}

private struct BLESignalBar: View {
    let rssi: Int
    var body: some View {
        GeometryReader { g in
            let level = min(max(Double(rssi + 100) / 60, 0), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(level > 0.6 ? Color.green : level > 0.3 ? .orange : .red)
                    .frame(width: g.size.width * level)
            }
        }
    }
}
