import Foundation
import Network

enum ReachOutcome: Equatable {
    case pending, running, ok, blocked, unknown
}

struct ReachItem: Identifiable {
    enum Kind {
        case tcp(host: String, port: UInt16)          // portquiz.net: send an HTTP request, expect "HTTP/"
        case tls(host: String, port: UInt16)          // a finished TLS handshake proves the path
        case banner(host: String, port: UInt16, prefix: String)   // server speaks first, e.g. "SSH-"
        case stun(host: String, port: UInt16)
        case dnsUDP(server: String)
        case dot(server: String)                      // a DNS answer over TLS, not just the handshake
        case ntp(host: String)
        case http3
        case doh
    }

    let id: String
    let group: String
    let title: String       // e.g. "リモートデスクトップ（TCP 3389）"
    let use: String         // what it is for
    let kind: Kind
    var outcome: ReachOutcome = .pending
    var ms: Double?
    var note: String?
}

/// Checks which kinds of traffic can leave this network.
/// TCP ports are tried against portquiz.net, which accepts connections on every port;
/// UDP needs a server that answers, so only protocols with a public responder (STUN, DNS, NTP, QUIC) are tested.
@Observable
@MainActor
final class ReachCheckModel {
    var items: [ReachItem] = ReachCheckModel.makeItems()
    var running = false
    var lastRun: Date?

    static func makeItems() -> [ReachItem] {
        let quiz = "portquiz.net"
        return [
            ReachItem(id: "web", group: "Web", title: "HTTPS（TCP 443）", use: "ふつうの Web", kind: .tls(host: "cloudflare.com", port: 443)),
            ReachItem(id: "h3", group: "Web", title: "HTTP/3・QUIC（UDP 443）", use: "速い Web、WARP の MASQUE 方式", kind: .http3),
            ReachItem(id: "http", group: "Web", title: "HTTP（TCP 80）", use: "暗号化なしの Web", kind: .tcp(host: quiz, port: 80)),
            ReachItem(id: "stun-g", group: "通話", title: "STUN（UDP 19302・Google）", use: "LINE・Meet・Discord などの通話の接続確立", kind: .stun(host: "stun.l.google.com", port: 19302)),
            ReachItem(id: "stun-cf", group: "通話", title: "STUN（UDP 3478）", use: "通話・ビデオ会議（標準ポート）", kind: .stun(host: "stun.cloudflare.com", port: 3478)),
            ReachItem(id: "dns", group: "DNS", title: "DNS（UDP 53・1.1.1.1）", use: "外の DNS サーバーを直接使う", kind: .dnsUDP(server: "1.1.1.1")),
            ReachItem(id: "dot", group: "DNS", title: "DNS over TLS（TCP 853）", use: "暗号化 DNS（Android のプライベート DNS など）", kind: .dot(server: "1.1.1.1")),
            ReachItem(id: "doh", group: "DNS", title: "DNS over HTTPS", use: "暗号化 DNS（ブラウザ・WARP）", kind: .doh),
            ReachItem(id: "ntp", group: "その他", title: "NTP（UDP 123）", use: "時刻合わせ", kind: .ntp(host: "time.apple.com")),
            ReachItem(id: "ssh", group: "リモート", title: "SSH（TCP 22・github.com）", use: "サーバーへのログイン、git", kind: .banner(host: "github.com", port: 22, prefix: "SSH-")),
            ReachItem(id: "rdp", group: "リモート", title: "リモートデスクトップ（TCP 3389）", use: "Windows のリモートデスクトップ", kind: .tcp(host: quiz, port: 3389)),
            ReachItem(id: "tv", group: "リモート", title: "TeamViewer（TCP 5938）", use: "TeamViewer", kind: .tls(host: "router1.teamviewer.com", port: 5938)),
            ReachItem(id: "vnc", group: "リモート", title: "VNC・画面共有（TCP 5900）", use: "Mac の画面共有など", kind: .tcp(host: quiz, port: 5900)),
            ReachItem(id: "ovpn", group: "VPN", title: "OpenVPN（TCP 1194）", use: "OpenVPN", kind: .tcp(host: quiz, port: 1194)),
            ReachItem(id: "pptp", group: "VPN", title: "PPTP（TCP 1723）", use: "古い VPN", kind: .tcp(host: quiz, port: 1723)),
            ReachItem(id: "smtp", group: "メール", title: "SMTP（TCP 25）", use: "サーバー間のメール送信", kind: .tcp(host: quiz, port: 25)),
            ReachItem(id: "sub", group: "メール", title: "メール送信（TCP 587）", use: "メールソフトからの送信", kind: .tcp(host: quiz, port: 587)),
            ReachItem(id: "imaps", group: "メール", title: "IMAPS（TCP 993）", use: "メールの受信", kind: .tcp(host: quiz, port: 993)),
            ReachItem(id: "alt", group: "その他", title: "TCP 8080・8443", use: "開発用サーバー、一部のアプリ", kind: .tcp(host: quiz, port: 8080)),
            ReachItem(id: "game", group: "その他", title: "TCP 25565", use: "Minecraft のサーバーなど", kind: .tcp(host: quiz, port: 25565)),
        ]
    }

    func run() async {
        guard !running else { return }
        running = true
        defer { running = false }
        for i in items.indices { items[i].outcome = .running; items[i].ms = nil; items[i].note = nil }
        await withTaskGroup(of: (String, ReachOutcome, Double?, String?).self) { group in
            for item in items {
                let kind = item.kind
                let id = item.id
                group.addTask {
                    let start = Date()
                    let (outcome, note) = await Self.check(kind)
                    return (id, outcome, Date().timeIntervalSince(start) * 1000, note)
                }
            }
            for await (id, outcome, ms, note) in group {
                if let i = items.firstIndex(where: { $0.id == id }) {
                    items[i].outcome = outcome
                    items[i].ms = outcome == .ok ? ms : nil
                    items[i].note = note
                }
            }
        }
        lastRun = Date()
    }

    nonisolated static func check(_ kind: ReachItem.Kind) async -> (ReachOutcome, String?) {
        switch kind {
        case .tcp(let host, let port):
            let request = Data("GET / HTTP/1.0\r\nHost: \(host)\r\n\r\n".utf8)
            return await exchange(host, port, send: request, expect: "HTTP/")
        case .tls(let host, let port):
            return await exchange(host, port, send: nil, expect: nil, tls: true)
        case .banner(let host, let port, let prefix):
            return await exchange(host, port, send: nil, expect: prefix)
        case .stun(let host, let port):
            var request = Data([0x00, 0x01, 0x00, 0x00, 0x21, 0x12, 0xA4, 0x42])
            request.append(contentsOf: (0..<12).map { _ in UInt8.random(in: 0...255) })
            guard let reply = await udp(host, port, request) else { return (.blocked, "応答なし") }
            return reply.count >= 2 && reply[0] == 0x01 && reply[1] == 0x01 ? (.ok, nil) : (.unknown, "想定外の応答")
        case .dot(let server):
            let q = dnsQuery()
            var framed = Data([UInt8(q.count >> 8), UInt8(q.count & 0xff)])
            framed.append(q)
            return await exchange(server, 853, send: framed, expect: "", tls: true)
        case .dnsUDP(let server):
            let q = dnsQuery()
            guard let reply = await udp(server, 53, q) else { return (.blocked, "応答なし") }
            return reply.count >= 2 && reply[0] == 0x12 && reply[1] == 0x34 ? (.ok, nil) : (.unknown, "想定外の応答")
        case .ntp(let host):
            var packet = Data(count: 48)
            packet[0] = 0x1B
            guard let reply = await udp(host, 123, packet) else { return (.blocked, "応答なし") }
            return reply.count >= 48 ? (.ok, nil) : (.unknown, "想定外の応答")
        case .http3:
            return await http3()
        case .doh:
            var request = URLRequest(url: URL(string: "https://1.1.1.1/dns-query?name=cloudflare.com&type=A")!, timeoutInterval: 5)
            request.setValue("application/dns-json", forHTTPHeaderField: "Accept")
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return (.blocked, nil) }
            return String(decoding: data, as: UTF8.self).contains("\"Answer\"") ? (.ok, nil) : (.unknown, "答えが空")
        }
    }

    /// Connects and, when asked, sends a request and checks the first bytes of the reply.
    /// Some firewalls accept every connection and only cut it once data flows, so a bare connect proves nothing.
    nonisolated static func exchange(_ host: String, _ port: UInt16, send: Data?, expect: String?,
                                     tls: Bool = false, timeout: Double = 5) async -> (ReachOutcome, String?) {
        let parameters: NWParameters = tls ? .tls : .tcp
        let connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: parameters)
        return await withCheckedContinuation { continuation in
            let once = Once()
            let connected = Flag()
            let finish: @Sendable (ReachOutcome, String?) -> Void = { outcome, note in
                once.run { connection.cancel(); continuation.resume(returning: (outcome, note)) }
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    connected.set()
                    guard let expect else { finish(.ok, nil); return }
                    if let send { connection.send(content: send, completion: .contentProcessed { _ in }) }
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 512) { data, _, isComplete, error in
                        if let data, !data.isEmpty {
                            let text = String(decoding: data.prefix(16), as: UTF8.self)
                            finish(text.hasPrefix(expect) ? .ok : .unknown, text.hasPrefix(expect) ? nil : "想定外の応答")
                        } else if error != nil || isComplete {
                            finish(.blocked, "接続後に切断（ファイアウォールの検査）")
                        }
                    }
                case .failed(let error):
                    finish(.blocked, tls && connected.value ? "暗号化の確立に失敗" : Self.describe(error))
                case .waiting(let error):
                    finish(.blocked, Self.describe(error))
                default: break
                }
            }
            connection.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                finish(.blocked, connected.value ? "接続できたが応答なし" : "応答なし")
            }
        }
    }

    /// A query for cloudflare.com A, id 0x1234.
    nonisolated static func dnsQuery() -> Data {
        var q = Data([0x12, 0x34, 0x01, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        for label in ["cloudflare", "com"] {
            q.append(UInt8(label.utf8.count))
            q.append(contentsOf: Array(label.utf8))
        }
        q.append(contentsOf: [0x00, 0x00, 0x01, 0x00, 0x01])
        return q
    }

    nonisolated static func describe(_ error: NWError) -> String {
        if case .posix(let code) = error {
            switch code {
            case .ECONNREFUSED: return "拒否された"
            case .ECONNRESET: return "切断された"
            case .ETIMEDOUT: return "応答なし"
            case .ENETUNREACH, .EHOSTUNREACH: return "届かない"
            default: break
            }
        }
        if case .tls = error { return "暗号化の確立に失敗" }
        return "つながらない"
    }

    /// Sends one datagram and waits for one back.
    nonisolated static func udp(_ host: String, _ port: UInt16, _ payload: Data, timeout: Double = 3) async -> Data? {
        let connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .udp)
        return await withCheckedContinuation { continuation in
            let once = Once()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    connection.send(content: payload, completion: .contentProcessed { _ in })
                    connection.receiveMessage { data, _, _, _ in
                        once.run { connection.cancel(); continuation.resume(returning: data) }
                    }
                case .failed:
                    once.run { connection.cancel(); continuation.resume(returning: nil) }
                default: break
                }
            }
            connection.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                once.run { connection.cancel(); continuation.resume(returning: nil) }
            }
        }
    }

    /// Asks for HTTP/3 directly; Cloudflare's trace says which protocol was actually used.
    nonisolated static func http3() async -> (ReachOutcome, String?) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: URL(string: "https://cloudflare.com/cdn-cgi/trace")!)
        request.assumesHTTP3Capable = true
        var used: String?
        for _ in 0..<2 {
            guard let (data, _) = try? await session.data(for: request) else { continue }
            let text = String(decoding: data, as: UTF8.self)
            used = text.split(separator: "\n").first { $0.hasPrefix("http=") }.map { String($0.dropFirst(5)) }
            if used == "http/3" { return (.ok, nil) }
        }
        return used == nil ? (.blocked, nil) : (.blocked, "\(used!) で接続（QUIC は通らず）")
    }
}

/// A thread-safe yes/no.
final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false
    func set() { lock.lock(); on = true; lock.unlock() }
    var value: Bool { lock.lock(); defer { lock.unlock() }; return on }
}

/// Runs a block only the first time, from any thread.
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func run(_ block: () -> Void) {
        lock.lock()
        let first = !done
        done = true
        lock.unlock()
        if first { block() }
    }
}
