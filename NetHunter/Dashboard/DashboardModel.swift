import Foundation

struct PingSummary {
    var host: String
    var sent = 0
    var received = 0
    var avg: Double?
    var max: Double?
    var jitter: Double?

    var lossPercent: Double { sent == 0 ? 100 : Double(sent - received) / Double(sent) * 100 }
}

struct DashFinding: Identifiable {
    enum Level: Int, Comparable {
        case bad = 0, warn = 1, info = 2, ok = 3
        static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }
    let id = UUID()
    let level: Level
    let text: String
    var tool: Tool?
}

/// Runs every check in a sensible order and turns the results into a short list of findings.
@Observable
@MainActor
final class DashboardModel {
    var running = false
    var stepText: String?
    var stepIndex = 0
    var stepCount = 0
    var lastRun: Date?
    var gateway: PingSummary?
    var internet: PingSummary?
    private var cancelled = false

    var includeSpeed = UserDefaults.standard.object(forKey: "diagSpeed") as? Bool ?? true {
        didSet { UserDefaults.standard.set(includeSpeed, forKey: "diagSpeed") }
    }
    var includeDNSBench = UserDefaults.standard.object(forKey: "diagDNS") as? Bool ?? true {
        didSet { UserDefaults.standard.set(includeDNSBench, forKey: "diagDNS") }
    }
    var includeLAN = UserDefaults.standard.object(forKey: "diagLAN") as? Bool ?? false {
        didSet { UserDefaults.standard.set(includeLAN, forKey: "diagLAN") }
    }

    struct Models {
        let wifi: WiFiModel
        let ip: IPInfoModel
        let vpn: VPNStatusModel
        let reach: ReachCheckModel
        let trace: TracerouteModel
        let dns: DNSBenchModel
        let speed: SpeedTestModel
        let lan: LANScanner
    }

    func run(_ m: Models) async {
        guard !running else { return }
        running = true
        cancelled = false
        defer { running = false; stepText = nil; lastRun = Date() }

        var steps = ["接続の情報と応答時間", "Wi-Fi の周り", "通信の制限と経路"]
        if includeDNSBench { steps.append("DNS の速さ") }
        if includeSpeed { steps.append("速度") }
        if includeLAN { steps.append("LAN の機器") }
        stepCount = steps.count
        func step(_ i: Int) -> Bool {
            guard !cancelled else { return false }
            stepIndex = i + 1
            stepText = steps[i]
            return true
        }
        var i = 0

        // 1. Quick and light: addresses, VPN, and pings to the router and the internet.
        guard step(i) else { return }
        let route = await NetInfo.defaultRoute()
        async let ipDone: Void = m.ip.refresh()
        async let vpnDone: Void = m.vpn.refresh()
        async let gw = Self.ping(route.gateway)
        async let net = Self.ping("1.1.1.1")
        gateway = await gw
        internet = await net
        _ = await (ipDone, vpnDone)
        i += 1

        // 2. A Wi-Fi scan takes the radio away for a moment, so it runs on its own.
        guard step(i) else { return }
        if m.wifi.current.powerOn && !m.wifi.scanning { await m.wifi.scan() }
        i += 1

        // 3. Blocked ports and the path; both are light and can share the time.
        guard step(i) else { return }
        async let reachDone: Void = m.reach.run()
        async let traceDone: Void = m.trace.run()
        _ = await (reachDone, traceDone)
        i += 1

        if includeDNSBench {
            guard step(i) else { return }
            await m.dns.run()
            i += 1
        }

        // The speed test fills the line, so nothing else runs beside it.
        if includeSpeed {
            guard step(i) else { return }
            let wifi = m.wifi
            m.speed.start(wifi: wifi.current, isScanning: { wifi.scanning }) { paused in wifi.scansPaused = paused }
            try? await Task.sleep(for: .milliseconds(300))
            while m.speed.running && !cancelled { try? await Task.sleep(for: .milliseconds(300)) }
            i += 1
        }

        if includeLAN {
            guard step(i) else { return }
            await m.lan.scan(currentBSSID: m.wifi.current.bssid)
            i += 1
        }
    }

    func cancel(_ m: Models) {
        cancelled = true
        if m.speed.running { m.speed.cancel() }
        if m.trace.running { m.trace.stop() }
        stepText = "止めています…"
    }

    nonisolated static func ping(_ host: String?) async -> PingSummary? {
        guard let host else { return nil }
        return await ping(host)
    }

    nonisolated static func ping(_ host: String) async -> PingSummary? {
        let r = await Shell.run("/sbin/ping", ["-c", "10", "-i", "0.2", "-t", "6", "-q", host])
        var s = PingSummary(host: host)
        for line in r.output.split(separator: "\n") {
            if line.contains("packets transmitted") {
                let nums = line.split(separator: ",").compactMap { $0.trimmingCharacters(in: .whitespaces).split(separator: " ").first.flatMap { Int($0) } }
                if nums.count >= 2 { s.sent = nums[0]; s.received = nums[1] }
            }
            if line.contains("min/avg/max"), let eq = line.split(separator: "=").last {
                let v = eq.trimmingCharacters(in: .whitespaces).split(separator: " ").first?.split(separator: "/").compactMap { Double($0) } ?? []
                if v.count >= 4 { s.avg = v[1]; s.max = v[2]; s.jitter = v[3] }
            }
        }
        return s.sent > 0 ? s : nil
    }

    // MARK: - Findings

    func findings(_ m: Models) -> [DashFinding] {
        var list: [DashFinding] = []
        let w = m.wifi.current

        // Wi-Fi
        if w.connected {
            if w.rssi < -75 {
                list.append(DashFinding(level: .bad, text: "Wi-Fi の電波が弱いです（\(w.rssi) dBm）。親機に近づくか、間の壁や家具を減らすと改善します。", tool: .wifi))
            } else if w.rssi < -67 {
                list.append(DashFinding(level: .warn, text: "Wi-Fi の電波がやや弱めです（\(w.rssi) dBm）。", tool: .wifi))
            }
            if w.snr < 20 && w.rssi >= -75 {
                list.append(DashFinding(level: .warn, text: "周りの雑音が大きく、電波の質（SN 比 \(w.snr) dB）が低めです。", tool: .wifi))
            }
            if w.band == .ghz24, let ssid = w.ssid,
               m.wifi.networks.contains(where: { $0.ssid == ssid && $0.band != .ghz24 && $0.rssi > -72 }) {
                list.append(DashFinding(level: .warn, text: "2.4 GHz でつながっています。同じ名前の 5 GHz も届いているので、そちらの方が速くなるはずです。", tool: .wifi))
            }
            let crowd = crowding(m.wifi)
            if crowd >= (w.band == .ghz24 ? 4 : 3) {
                list.append(DashFinding(level: .warn, text: "同じチャンネル帯を \(crowd) 個の Wi-Fi が使っていて混んでいます。親機のチャンネルを変えると改善することがあります。", tool: .wifi))
            }
        }

        // Router and internet
        if let g = gateway {
            if g.received == 0 {
                list.append(DashFinding(level: .warn, text: "ルーター（\(g.host)）が ping に応えません。応えない設定のルーターもあります。", tool: .ping))
            } else if g.lossPercent > 0 {
                list.append(DashFinding(level: .bad, text: "ルーターまでで \(Int(g.lossPercent))% のパケットが失われています。Wi-Fi か LAN の中に問題があります。", tool: .ping))
            } else if let avg = g.avg, avg > 20 {
                list.append(DashFinding(level: .warn, text: String(format: "ルーターまで %.0f ms かかっています（ふつうは数 ms）。Wi-Fi が混んでいるか、電波が弱い可能性があります。", avg), tool: .ping))
            }
        }
        if let n = internet {
            if n.received == 0 {
                list.append(DashFinding(level: .bad, text: "インターネット（1.1.1.1）に ping が届きません。", tool: .ping))
            } else if n.lossPercent > 0 {
                list.append(DashFinding(level: .warn, text: "インターネットまでで \(Int(n.lossPercent))% のパケットが失われています。", tool: .ping))
            } else if let avg = n.avg, avg > 60 {
                list.append(DashFinding(level: .warn, text: String(format: "インターネットまでの応答が %.0f ms と遅めです。", avg), tool: .ping))
            }
        }

        // DNS
        if let sys = m.dns.system, m.dns.lastRun != nil {
            if sys.unusable != nil || sys.median == nil {
                list.append(DashFinding(level: .bad, text: "今の DNS（\(sys.server)）から答えが返りません。", tool: .dnsBench))
            } else if let s = sys.median, let best = m.dns.fastest, let b = best.median, s - b >= 15 {
                list.append(DashFinding(level: s > 80 ? .warn : .info,
                                        text: "DNS は \(best.resolver.name)（\(best.resolver.transport)）にすると \(Int(s - b)) ms 速くなります（今 \(Int(s)) ms）。", tool: .dnsBench))
            }
        }

        // Restrictions
        if m.reach.hasResults {
            let blocked = m.reach.verdicts.filter { $0.level == .blocked }
            let limited = m.reach.verdicts.filter { $0.level == .limited }
            if !blocked.isEmpty {
                list.append(DashFinding(level: .bad, text: "使えないもの: " + blocked.map(\.id).joined(separator: "、") + "。", tool: .reach))
            }
            if !limited.isEmpty {
                list.append(DashFinding(level: .warn, text: "制限があるもの: " + limited.map(\.id).joined(separator: "、") + "。", tool: .reach))
            }
        }

        // Path
        if m.trace.finished, !m.trace.hops.isEmpty {
            if !m.trace.reached {
                list.append(DashFinding(level: .info, text: "経路: " + (m.trace.findings.first ?? "相手まで届きませんでした。"), tool: .trace))
            } else if let j = m.trace.biggestJump, j.ms >= 30 {
                list.append(DashFinding(level: .info, text: "経路: " + (m.trace.findings.dropFirst().first ?? ""), tool: .trace))
            }
        }

        // Speed
        if let r = m.speed.current ?? m.speed.history.first, Date().timeIntervalSince(r.date) < 3600 {
            if let d = r.downMbps {
                if d < 10 {
                    list.append(DashFinding(level: .bad, text: String(format: "下りが %.1f Mbps しか出ていません。動画や大きなダウンロードがつらい速さです。", d), tool: .speed))
                } else if d < 50 {
                    list.append(DashFinding(level: .warn, text: String(format: "下りは %.0f Mbps です。ふだん使いには足りますが、速くはありません。", d), tool: .speed))
                }
            }
            if let idle = r.latencyMs, let loaded = [r.loadedDownLatencyMs, r.loadedUpLatencyMs].compactMap({ $0 }).max(), loaded - idle > 100 {
                list.append(DashFinding(level: .warn, text: String(format: "通信が混むと応答が %.0f ms → %.0f ms に悪化します。大きな通信中はビデオ通話やゲームが遅れます。", idle, loaded), tool: .speed))
            }
        }

        // Settings worth knowing
        let s = m.ip.snapshot
        if m.ip.lastUpdate != nil {
            if !s.proxies.isEmpty {
                list.append(DashFinding(level: .info, text: "プロキシを使っています（\(s.proxies.joined(separator: "、"))）。", tool: .ipinfo))
            }
            if s.external6.ip == nil {
                list.append(DashFinding(level: .info, text: "IPv6 ではつながりません（IPv4 だけで通信しています）。", tool: .ipinfo))
            }
            if let mtu = s.mtu, mtu < 1500 {
                list.append(DashFinding(level: .info, text: "MTU が \(mtu) と小さめです。", tool: .ipinfo))
            }
        }
        if m.vpn.lastUpdate != nil {
            if let warp = m.vpn.traces.first(where: { $0.warp == "on" || $0.warp == "plus" }) {
                list.append(DashFinding(level: .info, text: "Cloudflare WARP を通っています（\(warp.id)）。", tool: .vpn))
            } else if let v = m.vpn.services.first(where: \.connected) {
                list.append(DashFinding(level: .info, text: "VPN「\(v.name)」がつながっています。", tool: .vpn))
            }
        }

        return list.sorted { $0.level < $1.level }
    }

    /// Networks (other than the one in use) whose channels overlap the current one and that are strong enough to matter.
    func crowding(_ wifi: WiFiModel) -> Int {
        guard let me = wifi.networks.first(where: \.isCurrent) else { return 0 }
        return wifi.networks.filter { n in
            !n.isCurrent && n.band == me.band && n.rssi > -75 && n.ssid != me.ssid &&
                abs(n.center - me.center) * 5 < Double(n.widthMHz + me.widthMHz) / 2
        }.count
    }
}
