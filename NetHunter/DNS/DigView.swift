import SwiftUI

enum DNSServer: String, CaseIterable, Identifiable {
    case system, router, cloudflare, google, quad9, custom
    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "Mac の設定どおり"
        case .router: "ルーター"
        case .cloudflare: "Cloudflare（1.1.1.1）"
        case .google: "Google（8.8.8.8）"
        case .quad9: "Quad9（9.9.9.9）"
        case .custom: "指定する"
        }
    }
}

struct DigRun: Identifiable {
    let id = UUID()
    let command: String
    let output: String
    let queryMs: Int?
    let status: String?
}

@Observable
@MainActor
final class DigModel {
    var name = "nk7.jp"
    var type = "A"
    var server: DNSServer = .system
    var customServer = ""
    var short = false
    var trace = false
    var dnssec = false
    var running = false
    var runs: [DigRun] = []
    var gateway: String?

    static let types = ["A", "AAAA", "CNAME", "MX", "NS", "TXT", "SOA", "CAA", "SRV", "HTTPS", "PTR", "ANY"]

    init() {
        Task { gateway = await NetInfo.defaultRoute().gateway }
    }

    var arguments: [String] {
        var args: [String] = []
        switch server {
        case .system: break
        case .router: if let gw = gateway { args.append("@" + gw) }
        case .cloudflare: args.append("@1.1.1.1")
        case .google: args.append("@8.8.8.8")
        case .quad9: args.append("@9.9.9.9")
        case .custom:
            let s = customServer.trimmingCharacters(in: .whitespaces)
            if !s.isEmpty { args.append("@" + s) }
        }
        let target = name.trimmingCharacters(in: .whitespaces)
        if type == "PTR" {
            args += ["-x", target]
        } else {
            args += [target, type]
        }
        if short { args.append("+short") }
        if trace { args.append("+trace") }
        if dnssec { args.append("+dnssec") }
        return args
    }

    func run() async {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        running = true
        defer { running = false }
        let args = arguments
        let result = await Shell.run("/usr/bin/dig", args)
        let out = result.output
        let ms = out.range(of: "Query time: ").flatMap { r in Int(out[r.upperBound...].prefix { $0.isNumber }) }
        let status = out.range(of: "status: ").map { r in String(out[r.upperBound...].prefix { $0.isLetter }) }
        runs.insert(DigRun(command: "dig " + args.joined(separator: " "), output: out, queryMs: ms, status: status), at: 0)
        if runs.count > 30 { runs.removeLast(runs.count - 30) }
    }
}

struct DigView: View {
    @Environment(DigModel.self) private var model
    @State private var selected: DigRun.ID?

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField(model.type == "PTR" ? "IP アドレス" : "ドメイン名", text: $model.name)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)
                    .onSubmit { Task { await model.run() } }
                Picker("種類", selection: $model.type) {
                    ForEach(DigModel.types, id: \.self) { Text($0).tag($0) }
                }
                .fixedSize()
                Picker("DNS サーバー", selection: $model.server) {
                    ForEach(DNSServer.allCases) { s in
                        Text(s == .router ? "ルーター（\(model.gateway ?? "?")）" : s.title).tag(s)
                    }
                }
                .fixedSize()
                if model.server == .custom {
                    TextField("例: 10.0.0.1", text: $model.customServer)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 130)
                }
                Button("調べる") { Task { await model.run() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.running)
                if model.running { ProgressView().controlSize(.small) }
            }
            HStack(spacing: 16) {
                Toggle("答えだけ（+short）", isOn: $model.short)
                Toggle("ルートからたどる（+trace）", isOn: $model.trace)
                Toggle("DNSSEC（+dnssec）", isOn: $model.dnssec)
                Spacer()
                Text("dig " + model.arguments.joined(separator: " "))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            .toggleStyle(.checkbox)

            HSplitView {
                List(model.runs, selection: $selected) { run in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(run.command.dropFirst(4)).font(.system(.callout, design: .monospaced)).lineLimit(1)
                        HStack(spacing: 8) {
                            if let s = run.status {
                                Text(s).foregroundStyle(s == "NOERROR" ? .green : .red)
                            }
                            if let ms = run.queryMs { Text("\(ms) ms") }
                        }
                        .font(.caption)
                    }
                    .tag(run.id)
                }
                .frame(minWidth: 200, idealWidth: 240, maxWidth: 320)

                ScrollView {
                    Text(current?.output ?? "ドメイン名を入れて「調べる」を押してください。")
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .background(Color(nsColor: .textBackgroundColor))
            }
        }
        .padding()
        .navigationTitle("DNS（dig）")
        .onChange(of: model.runs.first?.id) { _, id in selected = id }
    }

    private var current: DigRun? {
        model.runs.first { $0.id == selected } ?? model.runs.first
    }
}
