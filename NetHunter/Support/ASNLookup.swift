import Foundation

struct ASNInfo: Equatable {
    var asn: String
    var name: String
    var country: String?
    var prefix: String?
}

/// Finds the network (AS number and organisation) an IP address belongs to, with Team Cymru's DNS service.
/// This sends the IP address (as a DNS name) to the system's resolver and on to Team Cymru.
enum ASNLookup {
    static func lookup(_ ip: String) async -> (asn: String, name: String)? {
        guard let info = await info(ip) else { return nil }
        return (info.asn, info.name)
    }

    /// AS number, organisation, country code and announced prefix.
    static func info(_ ip: String) async -> ASNInfo? {
        let query: String
        if ip.contains(":") {
            guard let nibbles = ipv6Nibbles(ip) else { return nil }
            query = nibbles + ".origin6.asn.cymru.com"
        } else {
            let parts = ip.split(separator: ".")
            guard parts.count == 4 else { return nil }
            query = parts.reversed().joined(separator: ".") + ".origin.asn.cymru.com"
        }
        // "2907 | 163.51.0.0/16 | JP | apnic | 1994-01-01"
        guard let origin = await txt(query) else { return nil }
        let fields = origin.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let asn = fields.first?.split(separator: " ").first.map(String.init), !asn.isEmpty else { return nil }
        var result = ASNInfo(asn: asn, name: "AS\(asn)",
                             country: fields.count > 2 && !fields[2].isEmpty ? fields[2] : nil,
                             prefix: fields.count > 1 ? fields[1] : nil)
        // "2907 | JP | apnic | 1995-01-01 | SINET-AS Research Organization of Information and Systems, National Institute of Informatics, JP"
        if let info = await txt("AS\(asn).asn.cymru.com"),
           let name = info.split(separator: "|").last?.trimmingCharacters(in: .whitespaces), !name.isEmpty {
            result.name = name
        }
        return result
    }

    /// Private, shared (CGNAT), link-local and loopback addresses, which no public network announces.
    static func privateKind(_ ip: String) -> String? {
        if ip.contains(":") {
            let l = ip.lowercased()
            if l.hasPrefix("fe80") { return "リンクローカル" }
            if l.hasPrefix("fc") || l.hasPrefix("fd") { return "プライベート" }
            if l == "::1" { return "このMac" }
            return nil
        }
        guard let v = NetInfo.parse(ip) else { return nil }
        if v >> 24 == 10 || v >> 20 == 0xAC1 || v >> 16 == 0xC0A8 { return "プライベート" }
        if v >> 22 == (100 << 2 | 1) { return "CGNAT（共有）" }   // 100.64.0.0/10
        if v >> 16 == 0xA9FE { return "リンクローカル" }
        if v >> 24 == 127 { return "このMac" }
        return nil
    }

    private static func txt(_ name: String) async -> String? {
        let r = await Shell.run("/usr/bin/dig", ["+short", "+time=3", "+tries=1", "TXT", name])
        guard r.status == 0 else { return nil }
        let line = r.output.split(separator: "\n").first.map(String.init)?
            .trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
        return line?.isEmpty == false && line?.hasPrefix(";") == false ? line : nil
    }

    private static func ipv6Nibbles(_ ip: String) -> String? {
        var addr = in6_addr()
        guard inet_pton(AF_INET6, ip, &addr) == 1 else { return nil }
        let bytes = withUnsafeBytes(of: addr) { Array($0) }
        let hex = bytes.flatMap { [String($0 >> 4, radix: 16), String($0 & 0x0f, radix: 16)] }
        return hex.reversed().joined(separator: ".")
    }
}
