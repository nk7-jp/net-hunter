import Foundation
import Network

struct PortResult: Identifiable {
    enum State { case pending, open, closed, filtered }
    let id: Int                  // port
    var state: State = .pending
    var ms: Double?
    var banner: String?

    var service: String { PortScanModel.serviceNames[id] ?? "" }
}

@Observable
@MainActor
final class PortScanModel {
    var host = ""
    var portsText = "よく使うポート"
    var results: [PortResult] = []
    var running = false
    var progress = 0.0
    var message: String?
    var resolved: String?
    private var task: Task<Void, Never>?

    nonisolated static let common: [Int] = [20, 21, 22, 23, 25, 53, 67, 80, 81, 88, 110, 111, 119, 123, 135, 137, 139, 143, 161, 389, 443, 445,
                                465, 500, 515, 548, 554, 587, 631, 853, 873, 993, 995, 1080, 1194, 1433, 1521, 1723, 1883, 1900,
                                2049, 3000, 3128, 3306, 3389, 3478, 4443, 5000, 5001, 5060, 5222, 5353, 5432, 5900, 5938, 6379,
                                6881, 7000, 7547, 8000, 8008, 8009, 8080, 8081, 8443, 8554, 8888, 9000, 9100, 9200, 10000,
                                25565, 27017, 32400, 49152, 62078]

    nonisolated static let serviceNames: [Int: String] = [
        20: "FTP データ", 21: "FTP", 22: "SSH", 23: "Telnet", 25: "SMTP（メール送信）", 53: "DNS", 67: "DHCP", 80: "HTTP（Web）",
        81: "HTTP（別）", 88: "Kerberos", 110: "POP3", 111: "RPC", 119: "NNTP", 123: "NTP", 135: "Windows RPC", 137: "NetBIOS",
        139: "NetBIOS（ファイル共有）", 143: "IMAP", 161: "SNMP", 389: "LDAP", 443: "HTTPS（Web）", 445: "SMB（ファイル共有）",
        465: "SMTPS", 500: "IPsec IKE", 515: "LPD（印刷）", 548: "AFP（Mac のファイル共有）", 554: "RTSP（カメラ映像）",
        587: "SMTP 送信", 631: "IPP（印刷）", 853: "DNS over TLS", 873: "rsync", 993: "IMAPS", 995: "POP3S", 1080: "SOCKS",
        1194: "OpenVPN", 1433: "SQL Server", 1521: "Oracle", 1723: "PPTP", 1883: "MQTT", 1900: "UPnP", 2049: "NFS",
        3000: "開発用 Web", 3128: "プロキシ", 3306: "MySQL", 3389: "リモートデスクトップ", 3478: "STUN/TURN", 4443: "HTTPS（別）",
        5000: "UPnP・Synology・AirPlay", 5001: "Synology HTTPS", 5060: "SIP（電話）", 5222: "XMPP", 5353: "mDNS", 5432: "PostgreSQL",
        5900: "VNC（画面共有）", 5938: "TeamViewer", 6379: "Redis", 6881: "BitTorrent", 7000: "AirPlay", 7547: "TR-069（回線業者の管理）",
        8000: "Web（別）", 8008: "Chromecast", 8009: "Chromecast", 8080: "Web・プロキシ", 8081: "Web（別）", 8443: "HTTPS（管理画面）",
        8554: "RTSP（別）", 8888: "Web（別）", 9000: "Web（別）", 9100: "プリンター（RAW）", 9200: "Elasticsearch",
        10000: "Webmin", 25565: "Minecraft", 27017: "MongoDB", 32400: "Plex", 49152: "UPnP", 62078: "iPhone 同期",
    ]

    /// "22,80,8000-8010" → ports. "よく使うポート" or empty → the common list.
    static func parsePorts(_ text: String) -> [Int]? {
        let t = text.trimmingCharacters(in: .whitespaces)
        if t.isEmpty || t == "よく使うポート" { return common }
        var ports: [Int] = []
        for part in t.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "、" }) {
            let range = part.split(separator: "-").compactMap { Int($0) }
            if range.count == 2, range[0] <= range[1], range[0] > 0, range[1] < 65536 {
                ports += Array(range[0]...range[1])
            } else if range.count == 1, range[0] > 0, range[0] < 65536 {
                ports.append(range[0])
            } else {
                return nil
            }
        }
        var seen = Set<Int>()
        let unique = ports.filter { seen.insert($0).inserted }
        return unique.count <= 4096 ? unique : nil
    }

    func start() {
        guard !running else { return }
        let target = host.trimmingCharacters(in: .whitespaces)
        guard !target.isEmpty else { return }
        guard let ports = Self.parsePorts(portsText) else {
            message = "ポートの書き方が読めません（例: 22,80,443 や 8000-8100。最大 4096 個）"
            return
        }
        message = nil
        results = ports.map { PortResult(id: $0) }
        running = true
        progress = 0
        resolved = nil
        task = Task {
            defer { running = false }
            let r = await Shell.run("/usr/bin/dig", ["+short", "+time=2", "+tries=1", target, "A"])
            if NetInfo.parse(target) == nil {
                resolved = r.output.split(separator: "\n").map(String.init).first { NetInfo.parse($0) != nil }
            }
            var done = 0
            var next = 0
            await withTaskGroup(of: (Int, PortResult.State, Double?, String?).self) { group in
                func add() {
                    guard next < ports.count else { return }
                    let port = ports[next]
                    next += 1
                    group.addTask { await Self.check(target, port) }
                }
                for _ in 0..<min(48, ports.count) { add() }
                for await (port, state, ms, banner) in group {
                    if let i = results.firstIndex(where: { $0.id == port }) {
                        results[i].state = state
                        results[i].ms = ms
                        results[i].banner = banner
                    }
                    done += 1
                    progress = Double(done) / Double(ports.count)
                    if Task.isCancelled { group.cancelAll(); break }
                    add()
                }
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    /// Opens a TCP connection. Refused → closed, no answer → filtered.
    /// When it opens, waits a moment for a greeting (SSH, SMTP and FTP servers speak first).
    nonisolated static func check(_ host: String, _ port: Int) async -> (Int, PortResult.State, Double?, String?) {
        let connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: UInt16(port))!, using: .tcp)
        let start = Date()
        return await withCheckedContinuation { continuation in
            let once = Once()
            let finish: @Sendable (PortResult.State, Double?, String?) -> Void = { state, ms, banner in
                once.run {
                    connection.cancel()
                    continuation.resume(returning: (port, state, ms, banner))
                }
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    let ms = Date().timeIntervalSince(start) * 1000
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 256) { data, _, _, _ in
                        let text = data.map { String(decoding: $0, as: UTF8.self) }?
                            .split(whereSeparator: \.isNewline).first.map(String.init)?
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        finish(.open, ms, text?.isEmpty == false ? String(text!.prefix(80)) : nil)
                    }
                    DispatchQueue.global().asyncAfter(deadline: .now() + 0.8) { finish(.open, ms, nil) }
                case .failed(let error), .waiting(let error):
                    if case .posix(let code) = error, code == .ECONNREFUSED || code == .ECONNRESET {
                        finish(.closed, nil, nil)
                    } else {
                        finish(.filtered, nil, nil)
                    }
                default:
                    break
                }
            }
            connection.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { finish(.filtered, nil, nil) }
        }
    }

    var openPorts: [PortResult] { results.filter { $0.state == .open } }
    var summary: String? {
        guard !results.isEmpty, !running else { return nil }
        let open = openPorts.count
        let closed = results.filter { $0.state == .closed }.count
        let filtered = results.filter { $0.state == .filtered }.count
        return "開いている \(open)・閉じている \(closed)・応答なし \(filtered)（\(results.count) 個中）"
    }
}
