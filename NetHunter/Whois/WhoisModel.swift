import Foundation

struct WhoisField: Identifiable, Hashable {
    var id: String { label + value }
    let label: String
    let value: String
}

/// Looks up who holds a domain, IP address or AS number.
/// RDAP (over HTTPS) comes first because it works where port 43 is blocked; the classic whois command fills in when RDAP has nothing (such as .jp).
@Observable
@MainActor
final class WhoisModel {
    var query = ""
    var fields: [WhoisField] = []
    var raw = ""
    var source = ""
    var running = false
    var message: String?

    func run() async {
        let q = query.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
            .split(separator: "/").first.map(String.init) ?? ""
        guard !q.isEmpty, !running else { return }
        running = true
        defer { running = false }
        fields = []
        raw = ""
        message = nil
        source = ""

        let kind: String
        var value = q
        if q.uppercased().hasPrefix("AS"), Int(q.dropFirst(2)) != nil { kind = "autnum"; value = String(q.dropFirst(2)) }
        else if NetInfo.parse(q) != nil || q.contains(":") { kind = "ip" }
        else { kind = "domain" }

        if let (json, url) = await Self.rdap(kind: kind, value: value) {
            fields = Self.fields(from: json, kind: kind)
            raw = Self.pretty(json)
            source = "RDAP（\(url.host ?? "")）"
            if !fields.isEmpty { return }
        }

        // Classic whois; for .jp ask JPRS directly in English.
        var args = [q]
        if kind == "domain", q.lowercased().hasSuffix(".jp") { args = ["-h", "whois.jprs.jp", "\(q)/e"] }
        let r = await Shell.run("/usr/bin/whois", args)
        raw = r.output
        source = "whois"
        fields = Self.fields(fromText: r.output)
        if r.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || r.status != 0 && fields.isEmpty {
            message = "答えが返りませんでした。whois（43 番）がこのネットワークで止められている可能性があります。"
        }
    }

    nonisolated static func rdap(kind: String, value: String) async -> ([String: Any], URL)? {
        guard let url = URL(string: "https://rdap.org/\(kind)/\(value)") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue("application/rdap+json, application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return (json, http.url ?? url)
    }

    nonisolated static func fields(from j: [String: Any], kind: String) -> [WhoisField] {
        var list: [WhoisField] = []
        func add(_ l: String, _ v: String?) { if let v, !v.isEmpty { list.append(WhoisField(label: l, value: v)) } }

        add("名前", j["ldhName"] as? String ?? j["name"] as? String)
        add("ハンドル", j["handle"] as? String)
        if let s = j["startAddress"] as? String, let e = j["endAddress"] as? String { add("範囲", "\(s) 〜 \(e)") }
        if let cidrs = j["cidr0_cidrs"] as? [[String: Any]] {
            add("CIDR", cidrs.compactMap { c in
                guard let p = (c["v4prefix"] ?? c["v6prefix"]) as? String, let l = c["length"] as? Int else { return nil }
                return "\(p)/\(l)"
            }.joined(separator: ", "))
        }
        if let s = j["startAutnum"] as? Int { add("AS 番号", "AS\(s)") }
        add("国", j["country"] as? String)
        add("種類", j["type"] as? String)

        for entity in (j["entities"] as? [[String: Any]]) ?? [] {
            let roles = (entity["roles"] as? [String]) ?? []
            let name = vcardName(entity)
            if roles.contains("registrar") { add("レジストラ", name) }
            else if roles.contains("registrant") { add("登録者", name) }
            else if roles.contains("abuse") { add("不正連絡先", vcardEmail(entity) ?? name) }
            else if roles.contains("administrative") { add("管理者", name) }
            // nested abuse contacts (common for registrars and RIRs)
            for inner in (entity["entities"] as? [[String: Any]]) ?? [] where ((inner["roles"] as? [String]) ?? []).contains("abuse") {
                add("不正連絡先", vcardEmail(inner) ?? vcardName(inner))
            }
        }

        let iso = ISO8601DateFormatter()
        for event in (j["events"] as? [[String: Any]]) ?? [] {
            guard let action = event["eventAction"] as? String, let date = event["eventDate"] as? String else { continue }
            let label: String
            switch action {
            case "registration": label = "登録日"
            case "expiration": label = "有効期限"
            case "last changed": label = "最終更新"
            default: continue
            }
            let d = iso.date(from: date) ?? ISO8601DateFormatter.lenient.date(from: date)
            add(label, d.map { $0.formatted(date: .long, time: .omitted) } ?? date)
        }
        if let ns = j["nameservers"] as? [[String: Any]] {
            add("ネームサーバー", ns.compactMap { $0["ldhName"] as? String }.map { $0.lowercased() }.joined(separator: "\n"))
        }
        if let status = j["status"] as? [String] { add("状態", status.joined(separator: ", ")) }
        if let dnssec = (j["secureDNS"] as? [String: Any])?["delegationSigned"] as? Bool { add("DNSSEC", dnssec ? "署名あり" : "なし") }
        return list
    }

    nonisolated static func vcardName(_ entity: [String: Any]) -> String? {
        guard let card = entity["vcardArray"] as? [Any], card.count > 1, let props = card[1] as? [[Any]] else {
            return entity["handle"] as? String
        }
        for key in ["fn", "org"] {
            if let p = props.first(where: { ($0.first as? String) == key }), p.count > 3 {
                if let s = p[3] as? String, !s.isEmpty { return s }
                if let a = p[3] as? [String], let s = a.first { return s }
            }
        }
        return entity["handle"] as? String
    }

    nonisolated static func vcardEmail(_ entity: [String: Any]) -> String? {
        guard let card = entity["vcardArray"] as? [Any], card.count > 1, let props = card[1] as? [[Any]],
              let p = props.first(where: { ($0.first as? String) == "email" }), p.count > 3 else { return nil }
        return p[3] as? String
    }

    nonisolated static func pretty(_ json: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Picks the usual lines out of whois text.
    nonisolated static func fields(fromText text: String) -> [WhoisField] {
        let wanted: [(String, [String])] = [
            ("名前", ["domain name", "[domain name]", "netname", "inetnum", "inet6num", "aut-num"]),
            ("登録者", ["registrant organization", "registrant", "[registrant]", "org-name", "orgname", "organization", "descr"]),
            ("レジストラ", ["registrar"]),
            ("国", ["country"]),
            ("登録日", ["creation date", "created", "[created on]", "regdate"]),
            ("有効期限", ["registry expiry date", "registrar registration expiration date", "expiry date", "[expires on]"]),
            ("最終更新", ["updated date", "last-modified", "[last updated]", "updated"]),
            ("ネームサーバー", ["name server", "nserver", "[name server]"]),
            ("状態", ["domain status", "status", "[status]"]),
        ]
        var found: [String: [String]] = [:]
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("%"), !line.hasPrefix("#") else { continue }
            var key = "", value = ""
            if line.hasPrefix("["), let close = line.firstIndex(of: "]") {         // JPRS: "[Domain Name]   EXAMPLE.JP"
                key = String(line[...close]).lowercased()
                value = String(line[line.index(after: close)...]).trimmingCharacters(in: .whitespaces)
            } else if let colon = line.firstIndex(of: ":") {
                key = String(line[..<colon]).lowercased().trimmingCharacters(in: .whitespaces)
                value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            }
            guard !value.isEmpty else { continue }
            for (label, keys) in wanted where keys.contains(key) {
                if !(found[label]?.contains(value) ?? false) { found[label, default: []].append(value) }
            }
        }
        return wanted.compactMap { label, _ in
            found[label].map { WhoisField(label: label, value: $0.prefix(label == "ネームサーバー" ? 8 : 3).joined(separator: "\n")) }
        }
    }
}

extension ISO8601DateFormatter {
    nonisolated(unsafe) static let lenient: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}
