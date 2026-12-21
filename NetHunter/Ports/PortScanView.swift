import SwiftUI

struct PortScanView: View {
    @Environment(PortScanModel.self) private var model
    @Environment(LANScanner.self) private var lan
    @State private var showClosed = false

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                TextField("相手（名前か IP）", text: $model.host)
                    .textFieldStyle(.roundedBorder).frame(width: 200)
                    .onSubmit { model.start() }
                if !lan.devices.isEmpty {
                    Menu("LAN の機器") {
                        ForEach(lan.devices) { d in
                            Button("\(d.ip)　\(d.hostname ?? d.guess ?? d.vendor ?? "")") { model.host = d.ip }
                        }
                    }
                    .fixedSize()
                }
                TextField("ポート", text: $model.portsText)
                    .textFieldStyle(.roundedBorder).frame(width: 200)
                    .help("22,80,443 や 8000-8100 のように書きます。「よく使うポート」は 80 個ほどを調べます")
                Menu("例") {
                    Button("よく使うポート") { model.portsText = "よく使うポート" }
                    Button("Web") { model.portsText = "80,443,8000,8080,8443" }
                    Button("リモート操作") { model.portsText = "22,23,3389,5900,5938" }
                    Button("ファイル共有") { model.portsText = "21,139,445,548,2049" }
                    Button("1〜1024") { model.portsText = "1-1024" }
                }
                .fixedSize()
                if model.running {
                    Button("止める") { model.stop() }
                    ProgressView(value: model.progress).frame(width: 120)
                } else {
                    Button("調べる") { model.start() }.buttonStyle(.borderedProminent)
                }
                Spacer()
            }

            if let m = model.message { Text(m).foregroundStyle(.orange) }

            if model.results.isEmpty {
                Text("相手の機器のどのポート（入口）が開いているかを調べます。開いていれば、そのサービス（Web・SSH・共有など）が動いています。自分の機器か、調べてよい相手にだけ使ってください。")
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                HStack {
                    if let s = model.summary { Text(s).bold() }
                    if let r = model.resolved { Text("（\(r)）").foregroundStyle(.secondary).monospaced() }
                    Spacer()
                    Toggle("閉じているポートも表示", isOn: $showClosed).toggleStyle(.checkbox)
                }
                let rows = model.results.filter { showClosed || $0.state == .open || $0.state == .pending }
                Table(rows) {
                    TableColumn("ポート") { r in Text("\(r.id)").monospacedDigit() }.width(60)
                    TableColumn("状態") { r in
                        switch r.state {
                        case .pending: Text("…").foregroundStyle(.secondary)
                        case .open: Label("開いている", systemImage: "circle.fill").foregroundStyle(.green)
                        case .closed: Text("閉じている").foregroundStyle(.secondary)
                        case .filtered: Text("応答なし").foregroundStyle(.secondary)
                        }
                    }
                    .width(100)
                    TableColumn("よくある用途") { r in Text(r.service) }.width(min: 120, ideal: 200)
                    TableColumn("応答") { r in Text(r.ms.map { String(format: "%.0f ms", $0) } ?? "").monospacedDigit() }.width(60)
                    TableColumn("あいさつ（バナー）") { r in
                        Text(r.banner ?? "").monospaced().lineLimit(1).foregroundStyle(.secondary).textSelection(.enabled)
                            .help(r.banner ?? "")
                    }
                    .width(min: 120, ideal: 260)
                }
                Text("「応答なし」はファイアウォールで捨てられているか、相手がいないかのどちらかです。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationTitle("ポート確認")
        .task { if model.host.isEmpty { model.host = await NetInfo.defaultRoute().gateway ?? "" } }
    }
}
