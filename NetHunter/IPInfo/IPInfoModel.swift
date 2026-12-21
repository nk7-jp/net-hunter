import Foundation
import CoreWLAN

struct IPv6Entry: Identifiable, Hashable {
    var id: String { address }
    let address: String
    let prefixLength: Int?
    let kind: String     // 一時（外から見える） / 固定 / リンクローカル
}

struct ExternalAddress: Equatable {
    var ip: String?
    var network: ASNInfo?
    var colo: String?
    var error: String?
}

/// Everything about the current connection, gathered from the system's own tools.
struct ConnectionSnapshot {
    var interface: String?
    var serviceName: String?        // "Wi-Fi", "USB 10/100/1000 LAN"
    var macAddress: String?
    var mtu: Int?
    var media: String?
    var ipv4: String?
    var subnetMask: String?
    var prefixLength: Int?
    var router: String?
    var routerMAC: String?
    var ipv6: [IPv6Entry] = []
    var ipv6Router: String?
    var dhcp: Bool?
    var dhcpServer: String?
    var leaseSeconds: Int?
    var dnsServers: [String] = []
    var dnsManual: [String] = []    // servers typed into System Settings, empty when automatic
    var searchDomains: [String] = []
    var proxies: [String] = []      // "HTTPS proxy.example:8080", "自動設定 http://…/proxy.pac"
    var external4 = ExternalAddress()
    var external6 = ExternalAddress()

    var behindNAT: Bool? {
        guard let local = ipv4, let ext = external4.ip else { return nil }
        return local != ext
    }
    var macIsPrivate: Bool { macAddress.map { VendorDatabase.isLocallyAdministered($0) } ?? false }
    var hasGlobalIPv6: Bool { ipv6.contains { $0.kind != "リンクローカル" } }
}

@Observable
@MainActor
final class IPInfoModel {
    var snapshot = ConnectionSnapshot()
    var loading = false
    var lastUpdate: Date?

    func refresh() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }

        await VendorDatabase.shared.loadIfNeeded()
        let route = await NetInfo.defaultRoute()
        var s = ConnectionSnapshot()
        s.interface = route.interface
        s.router = route.gateway

        async let v4 = VPNStatusModel.trace(id: "IPv4", url: "https://1.1.1.1/cdn-cgi/trace")
        async let v6 = VPNStatusModel.trace(id: "IPv6", url: "https://[2606:4700:4700::1111]/cdn-cgi/trace")
        async let dns = Shell.run("/usr/sbin/scutil", ["--dns"])
        async let proxy = Shell.run("/usr/sbin/scutil", ["--proxy"])
        async let route6 = Shell.run("/sbin/route", ["-n", "get", "-inet6", "default"])
        async let order = Shell.run("/usr/sbin/networksetup", ["-listnetworkserviceorder"])

        if let ifname = route.interface {
            async let ifc = Shell.run("/sbin/ifconfig", [ifname])
            async let packet = Shell.run("/usr/sbin/ipconfig", ["getpacket", ifname])
            Self.applyIfconfig((await ifc).output, to: &s)
            Self.applyDHCP(await packet, to: &s)
            if let gw = route.gateway, let gwValue = NetInfo.parse(gw) {
                // Make sure the router is in the ARP table, then read it (any interface index, in case of scoped entries).
                _ = await Shell.run("/sbin/ping", ["-c", "1", "-t", "1", "-q", gw])
                s.routerMAC = NetInfo.arpTable(interface: ifname)[gwValue] ?? NetInfo.arpTable(interface: "")[gwValue]
            }
            // Inside the app, ifconfig and getifaddrs may show the placeholder 02:00:00:00:00:00; CoreWLAN gives the address in use.
            if s.macAddress == nil || s.macAddress == Self.placeholderMAC {
                s.macAddress = CWWiFiClient.shared().interface(withName: ifname)?.hardwareAddress()
                    ?? NetInfo.macAddress(of: ifname)
            }
            if s.macAddress == Self.placeholderMAC { s.macAddress = nil }
            s.serviceName = Self.serviceName(for: ifname, in: (await order).output)
            if let service = s.serviceName {
                let manual = await Shell.run("/usr/sbin/networksetup", ["-getdnsservers", service])
                s.dnsManual = manual.output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { $0.contains(".") || $0.contains(":") }
                    .filter { !$0.contains(" ") }
            }
        }
        Self.applyDNS((await dns).output, to: &s)
        s.proxies = Self.proxies((await proxy).output)
        for line in (await route6).output.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, parts[0] == "gateway" { s.ipv6Router = parts[1] }
        }

        let t4 = await v4, t6 = await v6
        s.external4 = ExternalAddress(ip: t4.ip, colo: t4.colo, error: t4.error)
        s.external6 = ExternalAddress(ip: t6.ip, colo: t6.colo, error: t6.ip == nil ? (t6.error ?? "IPv6 ではつながりません") : nil)
        async let n4 = Self.network(of: t4.ip)
        async let n6 = Self.network(of: t6.ip)
        s.external4.network = await n4
        s.external6.network = await n6

        snapshot = s
        lastUpdate = Date()
    }

    nonisolated static let placeholderMAC = "02:00:00:00:00:00"

    nonisolated static func network(of ip: String?) async -> ASNInfo? {
        guard let ip else { return nil }
        return await ASNLookup.info(ip)
    }

    // MARK: - Parsing

    /// `ifconfig en0`: mtu on the first line, then ether, inet, inet6, media.
    nonisolated static func applyIfconfig(_ text: String, to s: inout ConnectionSnapshot) {
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let words = line.split(separator: " ").map(String.init)
            if let i = words.firstIndex(of: "mtu"), i + 1 < words.count { s.mtu = Int(words[i + 1]) }
            guard let key = words.first else { continue }
            switch key {
            case "ether":
                if words.count > 1 { s.macAddress = words[1] }
            case "inet":
                guard words.count > 1, s.ipv4 == nil else { continue }
                s.ipv4 = words[1]
                if let i = words.firstIndex(of: "netmask"), i + 1 < words.count,
                   let mask = UInt32(words[i + 1].replacingOccurrences(of: "0x", with: ""), radix: 16) {
                    s.subnetMask = NetInfo.string(mask)
                    s.prefixLength = mask.nonzeroBitCount
                }
            case "inet6":
                guard words.count > 1 else { continue }
                let address = words[1].split(separator: "%").first.map(String.init) ?? words[1]
                let prefix = words.firstIndex(of: "prefixlen").flatMap { $0 + 1 < words.count ? Int(words[$0 + 1]) : nil }
                let kind: String
                if address.lowercased().hasPrefix("fe80") { kind = "リンクローカル" }
                else if words.contains("temporary") { kind = "一時（外から見える）" }
                else if words.contains("deprecated") { kind = "古い（使われない）" }
                else { kind = "固定" }
                s.ipv6.append(IPv6Entry(address: address, prefixLength: prefix, kind: kind))
            case "media:":
                s.media = words.dropFirst().joined(separator: " ")
            default:
                break
            }
        }
    }

    /// `ipconfig getpacket en0` prints the DHCP reply, or nothing when the address was set by hand.
    nonisolated static func applyDHCP(_ result: ShellResult, to s: inout ConnectionSnapshot) {
        let text = result.output
        guard result.status == 0, text.contains("op = BOOTREPLY") || text.contains("server_identifier") else {
            s.dhcp = s.ipv4 == nil ? nil : false
            return
        }
        s.dhcp = true
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            if parts[0].hasPrefix("server_identifier") { s.dhcpServer = parts[1] }
            if parts[0].hasPrefix("lease_time") {
                let v = parts[1].replacingOccurrences(of: "0x", with: "")
                s.leaseSeconds = Int(v, radix: parts[1].hasPrefix("0x") ? 16 : 10)
            }
        }
    }

    /// The first resolver of `scutil --dns` is the one ordinary lookups use.
    nonisolated static func applyDNS(_ text: String, to s: inout ConnectionSnapshot) {
        var inFirst = false
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("resolver #") {
                if inFirst { break }
                inFirst = line == "resolver #1"
                continue
            }
            guard inFirst else { continue }
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            if parts[0].hasPrefix("nameserver"), !s.dnsServers.contains(parts[1]) { s.dnsServers.append(parts[1]) }
            if parts[0].hasPrefix("search domain"), !s.searchDomains.contains(parts[1]) { s.searchDomains.append(parts[1]) }
        }
    }

    nonisolated static func proxies(_ text: String) -> [String] {
        var d: [String: String] = [:]
        for raw in text.split(separator: "\n") {
            let parts = raw.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2 { d[parts[0]] = parts[1] }
        }
        var list: [String] = []
        for (name, key) in [("HTTP", "HTTP"), ("HTTPS", "HTTPS"), ("SOCKS", "SOCKS"), ("FTP", "FTP")]
        where d["\(key)Enable"] == "1" {
            let host = d["\(key)Proxy"] ?? "?"
            list.append("\(name)  \(host)\(d["\(key)Port"].map { ":\($0)" } ?? "")")
        }
        if d["ProxyAutoConfigEnable"] == "1" { list.append("自動設定  \(d["ProxyAutoConfigURLString"] ?? "")") }
        if d["ProxyAutoDiscoveryEnable"] == "1" { list.append("自動検出（WPAD）") }
        return list
    }

    /// `networksetup -listnetworkserviceorder`: "(1) Wi-Fi" followed by "(Hardware Port: Wi-Fi, Device: en0)".
    nonisolated static func serviceName(for interface: String, in text: String) -> String? {
        var last: String?
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("("), let close = line.firstIndex(of: ")"), !line.hasPrefix("(Hardware") {
                last = String(line[line.index(after: close)...]).trimmingCharacters(in: .whitespaces)
            } else if line.contains("Device: \(interface))") {
                return last
            }
        }
        return nil
    }

    /// The snapshot as plain text, for the copy button.
    var text: String {
        let s = snapshot
        var lines: [String] = []
        func add(_ k: String, _ v: String?) { if let v, !v.isEmpty { lines.append("\(k): \(v)") } }
        add("接続", [s.serviceName, s.interface].compactMap { $0 }.joined(separator: " / "))
        add("IPv4", s.ipv4.map { "\($0)/\(s.prefixLength ?? 0)" })
        add("ルーター", s.router)
        for e in s.ipv6 { add("IPv6（\(e.kind)）", e.address) }
        add("IPv6 ルーター", s.ipv6Router)
        add("DNS", s.dnsServers.joined(separator: ", "))
        add("検索ドメイン", s.searchDomains.joined(separator: ", "))
        add("プロキシ", s.proxies.isEmpty ? "なし" : s.proxies.joined(separator: ", "))
        add("外から見た IPv4", s.external4.ip)
        add("外から見た IPv6", s.external6.ip)
        add("ネットワーク", s.external4.network.map { "AS\($0.asn) \($0.name)" })
        add("MTU", s.mtu.map(String.init))
        add("MAC", s.macAddress)
        return lines.joined(separator: "\n")
    }
}
