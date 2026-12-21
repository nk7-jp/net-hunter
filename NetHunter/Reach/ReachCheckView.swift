import SwiftUI

struct ReachCheckView: View {
    @Environment(ReachCheckModel.self) private var model

    private var groups: [String] {
        var seen: [String] = []
        for item in model.items where !seen.contains(item.group) { seen.append(item.group) }
        return seen
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Button(model.running ? "確かめています…" : "確かめる") { Task { await model.run() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.running)
                    if model.running { ProgressView().controlSize(.small) }
                    Spacer()
                    let ok = model.items.filter { $0.outcome == .ok }.count
                    let ng = model.items.filter { $0.outcome == .blocked }.count
                    if model.lastRun != nil {
                        Text("通る \(ok)　通らない \(ng)").foregroundStyle(.secondary)
                    }
                }
                Text("このネットワークから外へ、どの種類の通信が出られるかを確かめます。TCP は portquiz.net（全ポートで待っている外部のテスト用サーバー）に HTTP で話しかけて返事が来るか（つながってすぐ切られる場合は「通らない」）、UDP は STUN・DNS・NTP・QUIC で返事が来るかで判断します。VPN を使っていると、VPN の外ではなく中の結果になります。")
                    .font(.callout).foregroundStyle(.secondary)

                if model.hasResults && !model.running {
                    VerdictPanel(headline: model.headline, verdicts: model.verdicts)
                }

                DisclosureGroup("項目ごとの結果") {
                ForEach(groups, id: \.self) { group in
                    GroupBox(group) {
                        VStack(spacing: 6) {
                            ForEach(model.items.filter { $0.group == group }) { item in
                                HStack(alignment: .firstTextBaseline) {
                                    icon(item.outcome).frame(width: 22)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(item.title).bold()
                                        Text(item.use).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if let note = item.note { Text(note).font(.caption).foregroundStyle(.secondary) }
                                    Text(item.ms.map { String(format: "%.0f ms", $0) } ?? "")
                                        .monospacedDigit().foregroundStyle(.secondary).frame(width: 64, alignment: .trailing)
                                }
                            }
                        }
                        .padding(4)
                    }
                }
                }
            }
            .padding()
        }
        .navigationTitle("通信チェック")
    }

    @ViewBuilder
    func icon(_ outcome: ReachOutcome) -> some View {
        switch outcome {
        case .pending: Image(systemName: "circle").foregroundStyle(.tertiary)
        case .running: ProgressView().controlSize(.mini)
        case .ok: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .blocked: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        case .unknown: Image(systemName: "questionmark.circle.fill").foregroundStyle(.orange)
        }
    }
}

private struct VerdictPanel: View {
    let headline: String
    let verdicts: [ReachVerdict]

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Text(headline).font(.title3.bold())
                ForEach(verdicts.filter { $0.level != .ok }) { v in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: v.level == .blocked ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(v.level == .blocked ? .red : .orange)
                            .frame(width: 18)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(v.id).bold()
                                Text(v.level == .blocked ? "できない" : "制限あり")
                                    .font(.caption.bold())
                                    .foregroundStyle(v.level == .blocked ? .red : .orange)
                            }
                            Text(v.reason).font(.callout).foregroundStyle(.secondary)
                            if let w = v.workaround {
                                Label(w, systemImage: "lightbulb").font(.callout).foregroundStyle(.blue)
                            }
                        }
                    }
                }
                let ok = verdicts.filter { $0.level == .ok }
                if !ok.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        Text("問題なし: " + ok.map(\.id).joined(separator: "、")).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
        }
    }
}
