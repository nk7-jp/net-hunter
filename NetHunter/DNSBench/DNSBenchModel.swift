import Foundation

struct DNSResolver: Identifiable, Hashable {
    enum Kind: Hashable {
        case system                  // the server macOS is using now, over UDP 53
        case udp(String)
        case doh(String)             // RFC 8484 endpoint
    }
    let id: String
    let name: String
    let kind: Kind

    var transport: String {
        switch kind {
        case .system, .udp: "UDP 53"
        case .doh: "DoH（暗号化）"
        }
    }
    var address: String {
        switch kind {
        case .system: ""
        case .udp(let s): s
        case .doh(let url): URL(string: url)?.host ?? url
        }
    }
}

struct DNSBenchRow: Identifiable {
    let id: String
    let resolver: DNSResolver
    var server: String
    var times: [Double] = []
    var failures = 0
    var firstMs: Double?         // DoH: the first query, which also opens the connection
    var unusable: String?        // why it could not be used at all
    var done = false

    var median: Double? {
        let t = times.sorted()
        return t.isEmpty ? nil : t[t.count / 2]
    }
    var average: Double? { times.isEmpty ? nil : times.reduce(0, +) / Double(times.count) }
    var successRate: Double {
        let total = times.count + failures
        return total == 0 ? 0 : Double(times.count) / Double(total)
    }
}

@Observable
@MainActor
final class DNSBenchModel {
    var rows: [DNSBenchRow] = []
    var running = false
    var progress = 0.0
    var lastRun: Date?

    static let names = ["google.com", "youtube.com", "apple.com", "amazon.co.jp", "yahoo.co.jp",
                        "line.me", "x.com", "github.com", "wikipedia.org", "netflix.com"]

    static let resolvers: [DNSResolver] = [
        DNSResolver(id: "system", name: "今の設定", kind: .system),
        DNSResolver(id: "cf", name: "Cloudflare", kind: .udp("1.1.1.1")),
        DNSResolver(id: "google", name: "Google", kind: .udp("8.8.8.8")),
        DNSResolver(id: "quad9", name: "Quad9", kind: .udp("9.9.9.9")),
        DNSResolver(id: "adguard", name: "AdGuard", kind: .udp("94.140.14.14")),
        DNSResolver(id: "opendns", name: "OpenDNS", kind: .udp("208.67.222.222")),
        DNSResolver(id: "cf-doh", name: "Cloudflare", kind: .doh("https://cloudflare-dns.com/dns-query")),
        DNSResolver(id: "google-doh", name: "Google", kind: .doh("https://dns.google/dns-query")),
        DNSResolver(id: "quad9-doh", name: "Quad9", kind: .doh("https://dns.quad9.net/dns-query")),
        DNSResolver(id: "adguard-doh", name: "AdGuard", kind: .doh("https://dns.adguard-dns.com/dns-query")),
        DNSResolver(id: "iij-doh", name: "IIJ", kind: .doh("https://public.dns.iij.jp/dns-query")),
    ]

    var ranked: [DNSBenchRow] {
        rows.sorted { a, b in
            switch (a.median, b.median) {
            case let (x?, y?): x < y
            case (_?, nil): true
            case (nil, _?): false
            default: a.resolver.name < b.resolver.name
            }
        }
    }
    var system: DNSBenchRow? { rows.first { $0.resolver.kind == .system } }
    var fastest: DNSBenchRow? { ranked.first { $0.median != nil && $0.successRate >= 0.9 } }

    func run() async {
        guard !running else { return }
        running = true
        progress = 0
        defer { running = false; lastRun = Date() }

        let dns = await Shell.run("/usr/sbin/scutil", ["--dns"])
        var snap = ConnectionSnapshot()
        IPInfoModel.applyDNS(dns.output, to: &snap)
        let systemServer = snap.dnsServers.first

        rows = Self.resolvers.map { r in
            DNSBenchRow(id: r.id, resolver: r, server: r.kind == .system ? (systemServer ?? "?") : r.address)
        }
        let sessions = Dictionary(uniqueKeysWithValues: Self.resolvers.compactMap { r -> (String, URLSession)? in
            guard case .doh = r.kind else { return nil }
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 3
            config.httpMaximumConnectionsPerHost = 1
            config.urlCache = nil
            return (r.id, URLSession(configuration: config))
        })
        defer { sessions.values.forEach { $0.invalidateAndCancel() } }

        // Round 0, all at once: find the servers this network can't reach and open the DoH connections.
        await withTaskGroup(of: (String, Double?).self) { group in
            for row in rows {
                let r = row.resolver, server = row.server, session = sessions[r.id]
                group.addTask { (r.id, await Self.query(r, server: server, name: "example.com", session: session)) }
            }
            for await (id, ms) in group {
                guard let i = rows.firstIndex(where: { $0.id == id }) else { continue }
                if let ms {
                    rows[i].firstMs = ms
                } else {
                    rows[i].unusable = rows[i].resolver.transport == "UDP 53" ? "届きません（53番が止められている可能性）" : "つながりません"
                    rows[i].done = true
                }
            }
        }

        // Measured rounds, one query at a time so they don't slow each other down.
        let active = rows.filter { $0.unusable == nil }
        let total = Double(Self.names.count * max(active.count, 1))
        var count = 0.0
        for name in Self.names {
            for row in active.shuffled() {
                let ms = await Self.query(row.resolver, server: row.server, name: name, session: sessions[row.id])
                if let i = rows.firstIndex(where: { $0.id == row.id }) {
                    if let ms { rows[i].times.append(ms) } else { rows[i].failures += 1 }
                }
                count += 1
                progress = count / total
            }
        }
        for i in rows.indices { rows[i].done = true }
    }

    /// One lookup; the time in ms, or nil when it failed.
    nonisolated static func query(_ r: DNSResolver, server: String, name: String, session: URLSession?) async -> Double? {
        switch r.kind {
        case .system, .udp:
            // dig reports the time the query itself took, without the cost of starting the process.
            let out = await Shell.run("/usr/bin/dig", ["@\(server)", "+tries=1", "+time=2", "+noall", "+stats", "+comments", name, "A"])
            guard out.status == 0, out.output.contains("status: NOERROR") else { return nil }
            for line in out.output.split(separator: "\n") where line.contains("Query time:") {
                let digits = line.split(separator: ":").last?.split(separator: " ").first
                return digits.flatMap { Double($0) }
            }
            return nil
        case .doh(let endpoint):
            guard let session else { return nil }
            let wire = dnsQuery(name).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
            var request = URLRequest(url: URL(string: "\(endpoint)?dns=\(wire)")!)
            request.setValue("application/dns-message", forHTTPHeaderField: "Accept")
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = 3
            let start = Date()
            guard let (data, response) = try? await session.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  data.count > 12, data[3] & 0x0f == 0 else { return nil }
            return Date().timeIntervalSince(start) * 1000
        }
    }

    nonisolated static func dnsQuery(_ name: String) -> Data {
        var q = Data([0x00, 0x00, 0x01, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        for label in name.split(separator: ".") {
            let bytes = Array(label.utf8)
            q.append(UInt8(bytes.count))
            q.append(contentsOf: bytes)
        }
        q.append(contentsOf: [0x00, 0x00, 0x01, 0x00, 0x01])
        return q
    }

    /// One or two sentences for the top of the page and the dashboard.
    var summary: String? {
        guard lastRun != nil, !running else { return nil }
        guard let best = fastest, let bestMs = best.median else { return "どの DNS からも答えが返りませんでした。" }
        let label = "\(best.resolver.name)（\(best.resolver.transport)）"
        guard let sys = system else { return "いちばん速いのは \(label) で \(Int(bestMs)) ms でした。" }
        if sys.unusable != nil || sys.median == nil {
            return "今の DNS から答えが返りませんでした。いちばん速いのは \(label) で \(Int(bestMs)) ms です。"
        }
        let sysMs = sys.median!
        if best.id == sys.id || sysMs - bestMs < 5 {
            return "今の DNS（\(Int(sysMs)) ms）で十分速いです。変える必要はありません。"
        }
        return "今の DNS は \(Int(sysMs)) ms、いちばん速いのは \(label) で \(Int(bestMs)) ms でした（\(Int(sysMs - bestMs)) ms 速い）。"
    }
}
