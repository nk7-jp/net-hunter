import Foundation

struct LANDevice: Identifiable, Hashable {
    var id: String { ip }
    let ip: String
    let ipValue: UInt32
    var mac: String?
    var vendor: String?
    var hostname: String?
    var latencyMs: Double?
    var isSelf = false
    var isGateway = false

    /// Phones and Macs use a random "private" MAC per network; such addresses have the locally administered bit set.
    var isRandomMAC: Bool {
        guard let first = mac?.split(separator: ":").first, let byte = UInt8(first, radix: 16) else { return false }
        return byte & 0x02 != 0
    }
}

@Observable
@MainActor
final class LANScanner {
    var devices: [LANDevice] = []
    var scanning = false
    var progress = 0.0
    var subnet = ""
    var interface = ""
    var message: String?
    var lastScan: Date?

    private let vendors = VendorDatabase()

    func scan() async {
        guard !scanning else { return }
        scanning = true
        progress = 0
        message = nil
        defer { scanning = false }

        let route = await NetInfo.defaultRoute()
        guard let ifname = route.interface, let me = NetInfo.ipv4(of: ifname) else {
            message = "ネットワークにつながっていないようです。"
            return
        }
        interface = ifname
        // Larger networks are cut to the /24 around this Mac so a scan stays quick.
        let mask: UInt32 = me.prefixLength < 24 ? 0xFFFF_FF00 : me.netmask
        let network = me.address & mask
        let broadcast = network | ~mask
        subnet = "\(NetInfo.string(network))/\(mask.nonzeroBitCount)"
        if me.prefixLength < 24 { message = "/\(me.prefixLength) のネットワークなので、\(subnet) の範囲だけ調べます。" }
        guard broadcast > network + 1 else { return }
        let hosts = Array((network + 1)..<broadcast)

        // 1. Ping every address once. Even hosts that ignore ping answer ARP, which fills the ARP table.
        var latency: [UInt32: Double] = [:]
        var done = 0
        await withTaskGroup(of: (UInt32, Double?).self) { group in
            var next = 0
            while next < min(48, hosts.count) {
                let ip = hosts[next]
                next += 1
                group.addTask { (ip, await Self.pingOnce(NetInfo.string(ip))) }
            }
            while let result = await group.next() {
                if let ms = result.1 { latency[result.0] = ms }
                done += 1
                progress = Double(done) / Double(hosts.count) * 0.8
                if next < hosts.count {
                    let ip = hosts[next]
                    next += 1
                    group.addTask { (ip, await Self.pingOnce(NetInfo.string(ip))) }
                }
            }
        }

        // 2. Read the ARP table.
        let arp = await Self.readARP(interface: ifname)
        var found: [UInt32: LANDevice] = [:]
        for (ip, mac) in arp where ip > network && ip < broadcast {
            found[ip] = LANDevice(ip: NetInfo.string(ip), ipValue: ip, mac: mac, latencyMs: latency[ip])
        }
        for (ip, ms) in latency where found[ip] == nil {
            found[ip] = LANDevice(ip: NetInfo.string(ip), ipValue: ip, latencyMs: ms)
        }
        var selfDevice = found[me.address] ?? LANDevice(ip: NetInfo.string(me.address), ipValue: me.address)
        selfDevice.isSelf = true
        selfDevice.mac = selfDevice.mac ?? NetInfo.macAddress(of: ifname)
        selfDevice.hostname = Host.current().localizedName
        found[me.address] = selfDevice
        if let gw = route.gateway.flatMap(NetInfo.parse), found[gw] != nil { found[gw]?.isGateway = true }

        devices = found.values.sorted { $0.ipValue < $1.ipValue }
        progress = 0.85

        // 3. Names (reverse DNS, then mDNS) and vendors.
        await vendors.loadIfNeeded()
        for i in devices.indices {
            if let mac = devices[i].mac, !devices[i].isRandomMAC {
                devices[i].vendor = vendors.lookup(mac)
            }
        }
        let targets = devices.filter { !$0.isSelf }.map(\.ip)
        await withTaskGroup(of: (String, String?).self) { group in
            for ip in targets { group.addTask { (ip, await Self.hostname(for: ip)) } }
            for await (ip, name) in group {
                if let name, let i = devices.firstIndex(where: { $0.ip == ip }) { devices[i].hostname = name }
            }
        }
        if vendors.failed { message = (message.map { $0 + " " } ?? "") + "メーカー名の一覧を取得できませんでした。" }
        progress = 1
        lastScan = Date()
    }

    nonisolated static func pingOnce(_ ip: String) async -> Double? {
        let r = await Shell.run("/sbin/ping", ["-c", "1", "-W", "700", "-q", ip])
        guard r.status == 0 else { return nil }
        // round-trip min/avg/max/stddev = 1.234/1.234/1.234/0.000 ms
        guard let range = r.output.range(of: " = ") else { return 0 }
        return Double(r.output[range.upperBound...].prefix { $0.isNumber || $0 == "." })
    }

    nonisolated static func readARP(interface: String) async -> [UInt32: String] {
        let r = await Shell.run("/usr/sbin/arp", ["-an"])
        var table: [UInt32: String] = [:]
        // ? (10.0.0.1) at 0:1a:2b:3c:4d:5e on en0 ifscope [ethernet]
        for line in r.output.split(separator: "\n") {
            guard line.contains(" on \(interface) "),
                  let open = line.firstIndex(of: "("), let close = line.firstIndex(of: ")"),
                  let ip = NetInfo.parse(String(line[line.index(after: open)..<close])),
                  let at = line.range(of: " at ") else { continue }
            let mac = line[at.upperBound...].prefix { $0 != " " }
            guard mac.contains(":"), mac != "ff:ff:ff:ff:ff:ff" else { continue }
            table[ip] = NetInfo.normalizeMAC(String(mac))
        }
        return table
    }

    nonisolated static func hostname(for ip: String) async -> String? {
        let r = await Shell.run("/usr/bin/dig", ["+short", "+time=1", "+tries=1", "-x", ip])
        if r.status == 0, let name = cleanName(r.output) { return name }
        // Apple devices and many printers answer multicast DNS with their ".local" name.
        let m = await Shell.run("/usr/bin/dig", ["+short", "+time=1", "+tries=1", "-p", "5353", "@224.0.0.251", "-x", ip])
        if m.status == 0, let name = cleanName(m.output) { return name }
        return nil
    }

    nonisolated private static func cleanName(_ output: String) -> String? {
        guard let line = output.split(separator: "\n").first.map(String.init),
              !line.hasPrefix(";"), !line.isEmpty, !line.contains(" ") else { return nil }
        return line.hasSuffix(".") ? String(line.dropLast()) : line
    }
}
