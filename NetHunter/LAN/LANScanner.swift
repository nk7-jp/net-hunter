import Foundation

struct LANDevice: Identifiable {
    var id: String { ip }
    let ip: String
    let ipValue: UInt32
    var mac: String?
    var vendor: String?
    var hostname: String?
    var latencyMs: Double?
    var isSelf = false
    var isGateway = false
    var bonjour: BonjourInfo?
    var openPorts: [Int]?        // nil = not checked yet
    var webTitle: String?
    var guess: String?
    /// Its MAC sits right next to the BSSID this Mac is connected to.
    var isWiFiAP = false

    /// Phones and Macs use a random "private" MAC per network; such addresses have the locally administered bit set.
    var isRandomMAC: Bool {
        guard let mac else { return false }
        return VendorDatabase.isLocallyAdministered(mac)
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

    private let vendors = VendorDatabase.shared
    private let bonjour = BonjourScanner()

    func scan(currentBSSID: String? = nil) async {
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
        let arp = NetInfo.arpTable(interface: ifname)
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

        // 3. Vendors, Bonjour announcements and reverse DNS names (in parallel with Bonjour's few seconds).
        await vendors.loadIfNeeded()
        for i in devices.indices {
            if let mac = devices[i].mac, !devices[i].isRandomMAC {
                devices[i].vendor = vendors.lookup(mac)
            }
        }
        let targets = devices.filter { !$0.isSelf }.map(\.ip)
        async let bonjourResult = bonjour.scan(seconds: 5)
        await withTaskGroup(of: (String, String?).self) { group in
            for ip in targets { group.addTask { (ip, await Self.hostname(for: ip)) } }
            for await (ip, name) in group {
                if let name, let i = devices.firstIndex(where: { $0.ip == ip }) { devices[i].hostname = name }
            }
        }
        let announced = await bonjourResult
        for (ip, info) in announced where ip > network && ip < broadcast {
            if let i = devices.firstIndex(where: { $0.ipValue == ip }) {
                devices[i].bonjour = info
            } else {
                // Seen only through Bonjour (no ARP entry yet).
                devices.append(LANDevice(ip: NetInfo.string(ip), ipValue: ip, bonjour: info))
            }
        }
        let arpAgain = NetInfo.arpTable(interface: ifname)
        for i in devices.indices {
            if devices[i].mac == nil, let mac = arpAgain[devices[i].ipValue] {
                devices[i].mac = mac
                if !devices[i].isRandomMAC { devices[i].vendor = vendors.lookup(mac) }
            }
            if let name = devices[i].bonjour?.displayName, !devices[i].isSelf { devices[i].hostname = name }
            else if devices[i].hostname == nil, let host = devices[i].bonjour?.hostName {
                devices[i].hostname = host.hasSuffix(".") ? String(host.dropLast()) : host
            }
        }
        devices.sort { $0.ipValue < $1.ipValue }
        progress = 0.9

        // 4. Open ports and web page titles.
        let probeTargets = devices.filter { !$0.isSelf }.map(\.ip)
        await withTaskGroup(of: (String, [Int], String?).self) { group in
            for ip in probeTargets {
                group.addTask {
                    let ports = await DeviceProbe.openPorts(ip)
                    var title: String?
                    for port in [80, 8080] where ports.contains(port) {
                        title = await DeviceProbe.webTitle(ip, port: port)
                        if title != nil { break }
                    }
                    return (ip, ports, title)
                }
            }
            for await (ip, ports, title) in group {
                if let i = devices.firstIndex(where: { $0.ip == ip }) {
                    devices[i].openPorts = ports
                    devices[i].webTitle = title
                }
            }
        }
        for i in devices.indices {
            if let bssid = currentBSSID, let mac = devices[i].mac, !devices[i].isSelf {
                devices[i].isWiFiAP = Self.macsAreNeighbours(bssid, mac)
            }
            devices[i].guess = DeviceProbe.guess(devices[i])
        }

        if vendors.failed { message = (message.map { $0 + " " } ?? "") + "メーカー名の一覧を取得できませんでした。" }
        progress = 1
        lastScan = Date()
    }

    /// Access points use addresses next to each other for their LAN port and each radio.
    nonisolated static func macsAreNeighbours(_ a: String, _ b: String) -> Bool {
        func value(_ mac: String) -> UInt64? {
            let parts = NetInfo.normalizeMAC(mac).split(separator: ":").compactMap { UInt64($0, radix: 16) }
            guard parts.count == 6 else { return nil }
            return parts.reduce(0) { $0 << 8 | $1 } & ~(UInt64(0x02) << 40)
        }
        guard let x = value(a), let y = value(b) else { return false }
        return (x > y ? x - y : y - x) <= 0x20
    }

    nonisolated static func pingOnce(_ ip: String) async -> Double? {
        let r = await Shell.run("/sbin/ping", ["-c", "1", "-W", "700", "-q", ip])
        guard r.status == 0 else { return nil }
        // round-trip min/avg/max/stddev = 1.234/1.234/1.234/0.000 ms
        guard let range = r.output.range(of: " = ") else { return 0 }
        return Double(r.output[range.upperBound...].prefix { $0.isNumber || $0 == "." })
    }

    nonisolated static func hostname(for ip: String) async -> String? {
        let r = await Shell.run("/usr/bin/dig", ["+short", "+time=1", "+tries=1", "-x", ip])
        if r.status == 0, let name = cleanName(r.output) { return name }
        return nil
    }

    nonisolated private static func cleanName(_ output: String) -> String? {
        guard let line = output.split(separator: "\n").first.map(String.init),
              !line.hasPrefix(";"), !line.isEmpty, !line.contains(" ") else { return nil }
        return line.hasSuffix(".") ? String(line.dropLast()) : line
    }
}
