import Foundation

/// Finds the network (AS number and organisation) an IP address belongs to, with Team Cymru's DNS service.
/// This sends the IP address (as a DNS name) to the system's resolver and on to Team Cymru.
enum ASNLookup {
    static func lookup(_ ip: String) async -> (asn: String, name: String)? {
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
        guard let origin = await txt(query), let asn = origin.split(separator: "|").first?
            .trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) else { return nil }
        // "2907 | JP | apnic | 1995-01-01 | SINET-AS Research Organization of Information and Systems, National Institute of Informatics, JP"
        guard let info = await txt("AS\(asn).asn.cymru.com"),
              let name = info.split(separator: "|").last?.trimmingCharacters(in: .whitespaces) else {
            return (asn, "AS\(asn)")
        }
        return (asn, name)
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
