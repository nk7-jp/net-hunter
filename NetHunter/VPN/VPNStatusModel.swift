import Foundation

/// What Cloudflare sees of one connection path (from /cdn-cgi/trace).
struct TraceResult: Identifiable {
    let id: String          // "IPv4" / "IPv6" / "既定"
    var fields: [String: String] = [:]
    var error: String?

    var ip: String? { fields["ip"] }
    var colo: String? { fields["colo"] }
    var warp: String? { fields["warp"] }        // off / on / plus
    var gateway: String? { fields["gateway"] }  // off / on
    var http: String? { fields["http"] }
    var tls: String? { fields["tls"] }
    var sni: String? { fields["sni"] }          // plaintext / encrypted
    var kex: String? { fields["kex"] }
    var location: String? { fields["loc"] }

    var warpText: String {
        switch warp {
        case "on": "オン（WARP）"
        case "plus": "オン（WARP+）"
        case "off": "オフ"
        default: "-"
        }
    }

    /// Post-quantum key exchange (X25519MLKEM768 / X25519Kyber768…).
    var postQuantum: Bool { kex.map { $0.localizedCaseInsensitiveContains("mlkem") || $0.localizedCaseInsensitiveContains("kyber") } ?? false }
}

struct VPNService: Identifiable {
    let id = UUID()
    let name: String
    let status: String
    let kind: String
    var connected: Bool { status.localizedCaseInsensitiveContains("connected") && !status.localizedCaseInsensitiveContains("disconnected") }
}

struct TunnelInterface: Identifiable {
    var id: String { name }
    let name: String
    var addresses: [String]
}

@Observable
@MainActor
final class VPNStatusModel {
    var traces: [TraceResult] = []
    var services: [VPNService] = []
    var tunnels: [TunnelInterface] = []
    var defaultInterface: String?
    var warpCLI: [String] = []      // selected lines from warp-cli
    var warpInstalled = false
    var loading = false
    var lastUpdate: Date?

    private static let warpCLIPaths = [
        "/usr/local/bin/warp-cli",
        "/opt/homebrew/bin/warp-cli",
        "/Applications/Cloudflare WARP.app/Contents/Resources/warp-cli",
    ]

    func refresh() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }

        async let v4 = Self.trace(id: "IPv4", url: "https://1.1.1.1/cdn-cgi/trace")
        async let v6 = Self.trace(id: "IPv6", url: "https://[2606:4700:4700::1111]/cdn-cgi/trace")
        async let def = Self.trace(id: "名前で接続（既定）", url: "https://www.cloudflare.com/cdn-cgi/trace")
        async let nc = Shell.run("/usr/sbin/scutil", ["--nc", "list"])
        async let route = NetInfo.defaultRoute()

        traces = await [v4, v6, def]
        services = Self.parseServices((await nc).output)
        defaultInterface = (await route).interface
        tunnels = Self.tunnelInterfaces()

        if let cli = Self.warpCLIPaths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            warpInstalled = true
            let status = await Shell.run(cli, ["--accept-tos", "status"])
            let settings = await Shell.run(cli, ["--accept-tos", "settings"])
            let wanted = ["status", "mode", "protocol", "tunnel", "reason", "network", "families", "dns", "connected"]
            warpCLI = (status.output + "\n" + settings.output)
                .split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { line in !line.isEmpty && wanted.contains { line.localizedCaseInsensitiveContains($0) } }
                .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        } else {
            warpInstalled = services.contains { $0.name.localizedCaseInsensitiveContains("warp") || $0.kind.localizedCaseInsensitiveContains("cloudflare") }
            warpCLI = []
        }
        lastUpdate = Date()
    }

    nonisolated static func trace(id: String, url: String) async -> TraceResult {
        var result = TraceResult(id: id)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 6
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        do {
            let (data, _) = try await session.data(from: URL(string: url)!)
            for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
                let parts = line.split(separator: "=", maxSplits: 1).map(String.init)
                if parts.count == 2 { result.fields[parts[0]] = parts[1] }
            }
        } catch {
            result.error = id == "IPv6" ? "IPv6 ではつながりません" : error.localizedDescription
        }
        return result
    }

    /// `scutil --nc list`: * (Connected)  UUID VPN (com.cloudflare…) "Cloudflare WARP"  [VPN/…]
    nonisolated static func parseServices(_ output: String) -> [VPNService] {
        output.split(separator: "\n").compactMap { line -> VPNService? in
            guard line.hasPrefix("*"),
                  let open = line.firstIndex(of: "("), let close = line.firstIndex(of: ")") else { return nil }
            let status = String(line[line.index(after: open)..<close])
            let quoted = line.split(separator: "\"", omittingEmptySubsequences: false)
            let name = quoted.count >= 3 ? String(quoted[1]) : "?"
            var kind = ""
            if let lb = line.lastIndex(of: "["), let rb = line.lastIndex(of: "]"), lb < rb {
                kind = String(line[line.index(after: lb)..<rb])
            }
            return VPNService(name: name, status: status, kind: kind)
        }
    }

    /// utun / ipsec / ppp interfaces that carry an address (tunnels in use).
    nonisolated static func tunnelInterfaces() -> [TunnelInterface] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var result: [String: [String]] = [:]
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            let name = String(cString: entry.pointee.ifa_name)
            guard ["utun", "ipsec", "ppp", "tun", "wg"].contains(where: { name.hasPrefix($0) }),
                  let addr = entry.pointee.ifa_addr else { continue }
            let family = Int32(addr.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let len = socklen_t(family == AF_INET ? MemoryLayout<sockaddr_in>.size : MemoryLayout<sockaddr_in6>.size)
            guard getnameinfo(addr, len, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = String(cString: host)
            if text.hasPrefix("fe80") { continue }   // link-local only: not a tunnel in use
            result[name, default: []].append(text)
        }
        return result.map { TunnelInterface(name: $0.key, addresses: $0.value) }.sorted { $0.name < $1.name }
    }
}
