import SwiftUI

struct WhoisView: View {
    @Environment(WhoisModel.self) private var model
    @State private var showRaw = false

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                TextField("ドメイン・IP・AS 番号（例: nk7.jp、1.1.1.1、AS2907）", text: $model.query)
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 380)
                    .onSubmit { Task { await model.run() } }
                Button("調べる") { Task { await model.run() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.running)
                if model.running { ProgressView().controlSize(.small) }
                Spacer()
                if !model.source.isEmpty { Text("出典: \(model.source)").font(.caption).foregroundStyle(.secondary) }
            }
            if let m = model.message { Text(m).foregroundStyle(.orange) }

            if model.fields.isEmpty && model.raw.isEmpty && !model.running {
                Text("ドメインの持ち主・期限・ネームサーバー、IP アドレスや AS 番号を持つ組織を調べます。")
                    .foregroundStyle(.secondary)
            }

            if !model.fields.isEmpty {
                GroupBox {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                        ForEach(model.fields) { f in
                            GridRow(alignment: .firstTextBaseline) {
                                Text(f.label).foregroundStyle(.secondary)
                                Text(f.value).textSelection(.enabled)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }
            }

            if !model.raw.isEmpty {
                DisclosureGroup("元の返答", isExpanded: $showRaw) {
                    ScrollView {
                        Text(model.raw).font(.caption.monospaced()).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(minHeight: 200)
                }
            }
            Spacer(minLength: 0)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationTitle("whois")
    }
}
