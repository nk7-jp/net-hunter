import SwiftUI

struct HTTPInspectView: View {
    @Environment(HTTPInspectModel.self) private var model
    @State private var selectedHop: HTTPHop.ID?

    var body: some View {
        @Bindable var model = model
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    TextField("URL（例: https://example.com）", text: $model.urlText)
                        .textFieldStyle(.roundedBorder).frame(maxWidth: 420)
                        .onSubmit { Task { await model.run() } }
                    Button("調べる") { Task { await model.run() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.running)
                    if model.running { ProgressView().controlSize(.small) }
                    Spacer()
                }
                if let m = model.message { Text(m).foregroundStyle(.orange) }

                if model.hops.isEmpty && !model.running {
                    Text("Web サーバーの返事（ステータス・ヘッダー）、転送の流れ、HTTP/2・3 や TLS の種類、かかった時間、証明書の中身と期限を調べます。")
                        .foregroundStyle(.secondary)
                }

                if !model.hops.isEmpty {
                    GroupBox("転送の流れ") {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(model.hops) { hop in hopRow(hop) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                    }
                }

                if let last = model.hops.last, last.status != nil {
                    HStack(alignment: .top, spacing: 14) {
                        InfoBox(title: "接続", symbol: "bolt.horizontal") {
                            InfoRow("プロトコル", last.protocolName ?? "-")
                            InfoRow("TLS", [last.tlsVersion, last.cipher].compactMap { $0 }.joined(separator: "・").ifEmpty("-"))
                            InfoRow("つないだ先", last.remoteAddress ?? "-", mono: true)
                            if last.reusedConnection { InfoRow("", "前の接続を使い回し") }
                        }
                        InfoBox(title: "時間", symbol: "timer") {
                            InfoRow("名前解決", ms(last.dnsMs))
                            InfoRow("接続（TCP）", ms(last.connectMs))
                            InfoRow("暗号化（TLS）", ms(last.tlsMs))
                            InfoRow("返事を待つ", ms(last.waitMs))
                            InfoRow("全体", ms(last.totalMs))
                            InfoRow("本文", ByteCountFormatter.string(fromByteCount: Int64(last.bodyBytes), countStyle: .file))
                        }
                    }
                    InfoBox(title: "安全のためのヘッダー", symbol: "shield.lefthalf.filled") {
                        ForEach(model.securityHeaders, id: \.name) { h in
                            GridRow {
                                Image(systemName: h.present ? "checkmark.circle.fill" : "minus.circle")
                                    .foregroundStyle(h.present ? .green : .secondary)
                                Text(h.name).monospaced()
                                Text(h.note).foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                if !model.certificates.isEmpty { certificateBox }

                if let hop = model.hops.first(where: { $0.id == selectedHop }) ?? model.hops.last, !hop.headers.isEmpty {
                    GroupBox("ヘッダー（\(hop.url.host ?? "")・\(hop.status.map(String.init) ?? "")）") {
                        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                            ForEach(Array(hop.headers.enumerated()), id: \.offset) { _, h in
                                GridRow(alignment: .firstTextBaseline) {
                                    Text(h.0).monospaced().foregroundStyle(.secondary)
                                    Text(h.1).monospaced().textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                    }
                }
            }
            .padding()
        }
        .navigationTitle("HTTP ヘッダー・証明書")
    }

    private func hopRow(_ hop: HTTPHop) -> some View {
        Button { selectedHop = hop.id } label: {
            HStack(spacing: 8) {
                Text(hop.status.map(String.init) ?? "×")
                    .font(.body.monospacedDigit().bold())
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(statusColor(hop.status).opacity(0.2), in: RoundedRectangle(cornerRadius: 4))
                Text(hop.url.absoluteString).lineLimit(1).truncationMode(.middle)
                if let e = hop.error { Text(e).foregroundStyle(.red).lineLimit(1) }
                Spacer()
                if let p = hop.protocolName { Text(p).font(.caption).foregroundStyle(.secondary) }
                Text(ms(hop.totalMs)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var certificateBox: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: model.trusted == true ? "lock.fill" : "lock.slash.fill")
                        .foregroundStyle(model.trusted == true ? .green : .red)
                    Text(model.trusted == true ? "この Mac が信頼する証明書です" : "信頼できない証明書です").bold()
                    if let e = model.trustError { Text(e).font(.caption).foregroundStyle(.red).lineLimit(2) }
                }
                ForEach(Array(model.certificates.enumerated()), id: \.element.id) { index, c in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(index == 0 ? "サーバー" : index == model.certificates.count - 1 ? "ルート" : "中間")
                                .font(.caption2.bold()).padding(.horizontal, 5)
                                .background(.blue.opacity(0.15), in: Capsule())
                            Text(c.subject).bold().textSelection(.enabled)
                            if let o = c.organization { Text(o).foregroundStyle(.secondary) }
                        }
                        if let issuer = c.issuer, !issuer.isEmpty { Text("発行: \(issuer)").font(.callout).foregroundStyle(.secondary) }
                        HStack(spacing: 12) {
                            if let a = c.notBefore, let b = c.notAfter {
                                Text("\(a.formatted(date: .abbreviated, time: .omitted)) 〜 \(b.formatted(date: .abbreviated, time: .omitted))")
                            }
                            if let d = c.daysLeft {
                                Text(d < 0 ? "期限切れ" : "残り \(d) 日")
                                    .foregroundStyle(d < 0 ? .red : d < 14 ? .orange : .secondary).bold()
                            }
                            if let k = c.key { Text(k).foregroundStyle(.secondary) }
                        }
                        .font(.callout)
                        if index == 0 && !c.altNames.isEmpty {
                            Text("対象の名前: " + c.altNames.prefix(12).joined(separator: ", ") + (c.altNames.count > 12 ? " ほか \(c.altNames.count - 12) 件" : ""))
                                .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if index < model.certificates.count - 1 { Divider() }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
        } label: {
            Label("証明書", systemImage: "checkmark.seal").font(.headline)
        }
    }

    private func ms(_ v: Double?) -> String { v.map { String(format: "%.0f ms", $0) } ?? "-" }

    private func statusColor(_ s: Int?) -> Color {
        guard let s else { return .red }
        switch s {
        case 200..<300: return .green
        case 300..<400: return .blue
        case 400..<500: return .orange
        default: return .red
        }
    }
}

extension String {
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}
