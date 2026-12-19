import Foundation
import Network

/// Checks a device's common ports and web page to guess what it is.
enum DeviceProbe {
    static let ports: [(Int, String)] = [
        (22, "SSH"), (53, "DNS"), (80, "HTTP"), (443, "HTTPS"), (445, "SMB（ファイル共有）"), (548, "AFP（ファイル共有）"),
        (554, "RTSP（カメラ・映像）"), (631, "IPP（プリンター）"), (1883, "MQTT（IoT）"), (3389, "リモートデスクトップ"),
        (5000, "AirPlay など"), (7000, "AirPlay"), (8008, "Chromecast"), (8009, "Chromecast"), (8080, "HTTP（別ポート）"),
        (8443, "HTTPS（別ポート）"), (9100, "プリンター（RAW）"), (62078, "iPhone/iPad の同期"),
    ]

    static func portName(_ port: Int) -> String { ports.first { $0.0 == port }?.1 ?? "" }

    /// Tries a TCP connection; true when the port accepts it.
    static func isOpen(_ host: String, port: Int, timeout: Double = 1.2) async -> Bool {
        guard let p = NWEndpoint.Port(rawValue: UInt16(port)) else { return false }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: p, using: .tcp)
        return await withCheckedContinuation { continuation in
            let lock = NSLock()
            var done = false
            func finish(_ value: Bool) {
                lock.lock()
                defer { lock.unlock() }
                guard !done else { return }
                done = true
                connection.cancel()
                continuation.resume(returning: value)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(true)
                case .failed, .cancelled: finish(false)
                case .waiting: finish(false)
                default: break
                }
            }
            connection.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { finish(false) }
        }
    }

    static func openPorts(_ host: String) async -> [Int] {
        await withTaskGroup(of: (Int, Bool).self) { group in
            for (port, _) in ports {
                group.addTask { (port, await isOpen(host, port: port)) }
            }
            var open: [Int] = []
            for await (port, ok) in group where ok { open.append(port) }
            return open.sorted()
        }
    }

    /// The <title> of the device's web page (and its Server header), if it has one.
    static func webTitle(_ host: String, port: Int) async -> String? {
        guard let url = URL(string: "http://\(host):\(port)/") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 2.5)
        request.httpMethod = "GET"
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2.5
        config.timeoutIntervalForResource = 3
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        guard let (data, response) = try? await session.data(for: request) else { return nil }
        let server = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Server")
        let text = String(decoding: data.prefix(64_000), as: UTF8.self)
        var title: String?
        if let open = text.range(of: "<title", options: .caseInsensitive),
           let gt = text[open.upperBound...].firstIndex(of: ">"),
           let close = text.range(of: "</title>", options: .caseInsensitive, range: gt..<text.endIndex) {
            let t = text[text.index(after: gt)..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { title = t }
        }
        switch (title, server) {
        case let (t?, s?): return "\(t)（\(s)）"
        case let (t?, nil): return t
        case let (nil, s?): return "Server: \(s)"
        default: return nil
        }
    }

    /// A short guess at what the device is, from everything found.
    static func guess(_ d: LANDevice) -> String? {
        if d.isSelf { return "この Mac" }
        let types = d.bonjour?.types ?? []
        let ports = Set(d.openPorts ?? [])
        let model = d.bonjour?.model
        var kind: String?
        if d.isGateway { kind = "ルーター" }
        else if d.isWiFiAP { kind = "Wi-Fi 親機（推測）" }
        else if types.contains("_googlecast") || ports.contains(8008) || ports.contains(8009) { kind = "テレビ・Chromecast" }
        else if types.contains("_ipp") || types.contains("_printer") || types.contains("_pdl-datastream") || ports.contains(9100) || ports.contains(631) { kind = "プリンター" }
        else if types.contains("_apple-mobdev2") || ports.contains(62078) { kind = "iPhone・iPad" }
        else if types.contains("_airplay") || types.contains("_raop") { kind = types.contains("_companion-link") ? "Apple 機器（Mac・Apple TV・HomePod など）" : "AirPlay スピーカー・テレビ" }
        else if types.contains("_companion-link") { kind = "Apple 機器" }
        else if types.contains("_sonos") || types.contains("_spotify-connect") { kind = "スピーカー" }
        else if types.contains("_hap") || types.contains("_homekit") || types.contains("_matter") { kind = "スマートホーム機器" }
        else if ports.contains(554) { kind = "カメラ・映像機器" }
        else if ports.contains(445) || ports.contains(548) || types.contains("_smb") { kind = "PC・NAS（ファイル共有）" }
        else if ports.contains(3389) { kind = "Windows PC" }
        else if ports.contains(1883) || types.contains("_mqtt") { kind = "IoT 機器" }
        else if ports.contains(53) && (ports.contains(80) || ports.contains(443)) { kind = "ネットワーク機器（ルーター・AP）" }
        else if d.isRandomMAC && ports.isEmpty && types.isEmpty { kind = "スマホ・PC（ランダム MAC）" }
        else if ports.contains(80) || ports.contains(443) || ports.contains(8080) { kind = "管理画面のある機器" }

        if kind == nil, let vendor = d.vendor {
            kind = vendor.localizedCaseInsensitiveContains("apple") ? "Apple 機器" : "\(vendor) の機器"
        }

        switch (kind, model) {
        case let (k?, m?): return "\(k)：\(m)"
        case let (k?, nil): return k
        case let (nil, m?): return m
        default: return nil
        }
    }
}
