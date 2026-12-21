import Foundation

enum TraceProtocol: String, CaseIterable, Identifiable {
    // TCP needs packet capture (root), so only ICMP and UDP are offered.
    case icmp, udp
    var id: String { rawValue }
    var title: String {
        switch self {
        case .icmp: "ICMP（ping と同じ）"
        case .udp: "UDP（標準）"
        }
    }
}

struct TraceProbe: Hashable {
    let ip: String?
    let ms: Double?
}

struct TraceHop: Identifiable {
    let id: Int            // hop number, from 1
    var probes: [TraceProbe] = []
    var note: String?      // "!H" etc.

    var ips: [String] {
        var seen: [String] = []
        for p in probes { if let ip = p.ip, !seen.contains(ip) { seen.append(ip) } }
        return seen
    }
    var ip: String? { ips.first }
    var times: [Double] { probes.compactMap(\.ms) }
    var best: Double? { times.min() }
    var median: Double? {
        let t = times.sorted()
        return t.isEmpty ? nil : t[t.count / 2]
    }
    var lost: Int { probes.filter { $0.ms == nil }.count }
    var silent: Bool { ip == nil }
}

struct TraceSegment: Identifiable {
    let id: Int            // first hop
    let lastHop: Int
    let label: String      // "LAN" / "AS2907 SINET-AS" / "?"
    let country: String?
}

@Observable
@MainActor
final class TracerouteModel {
    var target = "1.1.1.1"
    var proto: TraceProtocol = .icmp
    var useIPv6 = false
    var hops: [TraceHop] = []
    var destinationIP: String?
    var running = false
    var finished = false
    var message: String?
    var lastRun: Date?

    /// Looked up once per address and kept between runs.
    var hostnames: [String: String] = [:]
    var networks: [String: ASNInfo] = [:]
    private var lookedUp: Set<String> = []
    private var process: StreamingProcess?
    private var silentRun = 0
    private var runID = 0
    private var continuation: CheckedContinuation<Void, Never>?

    static let presets = ["1.1.1.1", "8.8.8.8", "google.com", "apple.com", "cloudflare.com", "github.com"]

    func start() {
        stop()
        let host = target.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else { return }
        hops = []
        destinationIP = nil
        message = nil
        finished = false
        silentRun = 0
        running = true
        lastRun = Date()

        let path = useIPv6 ? "/usr/sbin/traceroute6" : "/usr/sbin/traceroute"
        var args = ["-n", "-q", "3", "-w", "2", "-m", "30"]
        if proto == .icmp { args.append("-I") }
        args.append(host)

        runID += 1
        let id = runID
        let p = StreamingProcess(path: path, arguments: args,
                                 onLine: { [weak self] line in
                                     MainActor.assumeIsolated { if self?.runID == id { self?.handle(line) } }
                                 },
                                 onExit: { [weak self] status in
                                     MainActor.assumeIsolated { if self?.runID == id { self?.exited(status) } }
                                 })
        process = p
        do {
            try p.start()
        } catch {
            message = error.localizedDescription
            running = false
        }
    }

    /// Runs a trace to the end (for the dashboard).
    func run() async {
        start()
        guard running else { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func stop() {
        process?.stop()
        process = nil
        if running {
            running = false
            finished = true
        }
        continuation?.resume()
        continuation = nil
    }

    private func exited(_ status: Int32) {
        running = false
        finished = true
        process = nil
        if hops.isEmpty && message == nil { message = "traceroute を実行できませんでした（終了コード \(status)）" }
        continuation?.resume()
        continuation = nil
    }

    // MARK: - Parsing

    func handle(_ line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("traceroute") {
            // "traceroute to google.com (142.250.196.110), 30 hops max, 52 byte packets"
            if let open = trimmed.firstIndex(of: "("), let close = trimmed.firstIndex(of: ")"), open < close {
                destinationIP = String(trimmed[trimmed.index(after: open)..<close])
            }
            if trimmed.contains("unknown host") || trimmed.contains("cannot resolve") { message = "名前を引けませんでした: \(target)" }
            return
        }
        if trimmed.contains("Warning:") { return }
        if trimmed.contains("No route to host") || trimmed.contains("Network is unreachable") {
            message = useIPv6 ? "この接続では IPv6 が使えません（IPv6 のインターネットにつながっていません）" : "相手への経路がありません（ネットワークにつながっていない可能性）"
            return
        }
        if trimmed.contains("pcap") || trimmed.contains("Operation not permitted") {
            message = "この方式は管理者権限が要るため使えません。ICMP を選んでください"
            return
        }
        if trimmed.contains("unknown host") || trimmed.contains("nodename nor servname") {
            message = "名前を引けませんでした: \(target)"
            return
        }
        let tokens = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard let first = tokens.first else { return }

        var index: Int
        var tokenStart = 0
        if let n = Int(first) {
            hops.append(TraceHop(id: n))
            index = hops.count - 1
            tokenStart = 1
        } else if !hops.isEmpty, Self.isAddress(first) {
            index = hops.count - 1        // another router answering for the same hop
        } else {
            return
        }

        var currentIP: String? = hops[index].probes.last?.ip
        var i = tokenStart
        while i < tokens.count {
            let t = tokens[i]
            if t == "*" {
                hops[index].probes.append(TraceProbe(ip: nil, ms: nil))
            } else if Self.isAddress(t) {
                currentIP = Self.clean(t)
                lookUp(currentIP!)
            } else if let v = Double(t), i + 1 < tokens.count, tokens[i + 1] == "ms" {
                hops[index].probes.append(TraceProbe(ip: currentIP, ms: v))
                i += 1
            } else if t.hasPrefix("!") {
                hops[index].note = Self.unreachableText(t)
            }
            i += 1
        }

        // Five silent hops in a row: the path is blocked or the far end doesn't answer. Stop waiting.
        if hops[index].silent && hops[index].probes.count >= 3 {
            silentRun += 1
            if silentRun >= 5 {
                message = "\(hops[index].id - 4) 段目から先は応答がないので、打ち切りました"
                process?.stop()
            }
        } else if !hops[index].silent {
            silentRun = 0
        }
    }

    nonisolated static func isAddress(_ token: String) -> Bool {
        let t = clean(token)
        if t.contains(":") { return t.allSatisfy { $0.isHexDigit || $0 == ":" || $0 == "." } }
        let parts = t.split(separator: ".")
        return parts.count == 4 && parts.allSatisfy { UInt8($0) != nil }
    }

    nonisolated static func clean(_ token: String) -> String {
        var t = token
        if t.hasPrefix("(") && t.hasSuffix(")") { t = String(t.dropFirst().dropLast()) }
        return t.split(separator: "%").first.map(String.init) ?? t
    }

    nonisolated static func unreachableText(_ flag: String) -> String {
        switch flag {
        case "!H": "ホストに届かない"
        case "!N": "ネットワークに届かない"
        case "!P": "プロトコルが拒否された"
        case "!S": "経路指定の失敗"
        case "!F": "パケットが大きすぎる"
        case "!X", "!A", "!C": "管理者により禁止"
        default: "届かない（\(flag)）"
        }
    }

    private func lookUp(_ ip: String) {
        guard !lookedUp.contains(ip) else { return }
        lookedUp.insert(ip)
        guard ASNLookup.privateKind(ip) == nil else { return }
        Task {
            async let name = Self.reverseName(ip)
            async let info = ASNLookup.info(ip)
            if let n = await name { hostnames[ip] = n }
            if let i = await info { networks[ip] = i }
        }
    }

    nonisolated static func reverseName(_ ip: String) async -> String? {
        let r = await Shell.run("/usr/bin/dig", ["+short", "+time=1", "+tries=1", "-x", ip])
        let name = r.output.split(separator: "\n").first.map(String.init)?
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        guard let name, !name.isEmpty, !name.hasPrefix(";") else { return nil }
        return name
    }

    // MARK: - Reading the result

    func networkLabel(_ ip: String?) -> String {
        guard let ip else { return "?" }
        if let kind = ASNLookup.privateKind(ip) { return kind }
        if let n = networks[ip] { return "AS\(n.asn) \(Self.shortName(n.name))" }
        return "?"
    }

    /// "SINET-AS Research Organization of …, JP" → "SINET-AS"
    nonisolated static func shortName(_ name: String) -> String {
        let first = name.split(separator: ",").first.map(String.init) ?? name
        let words = first.split(separator: " ")
        if let w = words.first, w.contains("-") || w.uppercased() == w, words.count > 2 { return String(w) }
        return first
    }

    var reached: Bool {
        guard let dest = destinationIP else { return false }
        return hops.last?.ips.contains(dest) ?? false
    }

    /// Consecutive hops in the same network, for the coloured bands and the route summary.
    var segments: [TraceSegment] {
        var list: [TraceSegment] = []
        var current: (start: Int, end: Int, label: String, cc: String?)?
        for hop in hops {
            guard let ip = hop.ip else { continue }
            let private_ = ASNLookup.privateKind(ip)
            let label = private_ != nil ? (private_ == "CGNAT（共有）" ? "CGNAT" : "LAN・構内") : networkLabel(ip)
            let cc = networks[ip]?.country
            if let c = current, c.label == label {
                current = (c.start, hop.id, label, c.cc ?? cc)
            } else {
                if let c = current { list.append(TraceSegment(id: c.start, lastHop: c.end, label: c.label, country: c.cc)) }
                current = (hop.id, hop.id, label, cc)
            }
        }
        if let c = current { list.append(TraceSegment(id: c.start, lastHop: c.end, label: c.label, country: c.cc)) }
        return list
    }

    /// The lowest time seen at this hop or any later one. Routers often answer slowly themselves,
    /// so a later hop being faster means the earlier delay was not on the path.
    var floor: [Int: Double] {
        var result: [Int: Double] = [:]
        var running = Double.infinity
        for hop in hops.reversed() {
            if let b = hop.best { running = min(running, b) }
            if running.isFinite { result[hop.id] = running }
        }
        return result
    }

    /// The biggest rise in the floor between two answering hops.
    var biggestJump: (from: Int, to: Int, ms: Double)? {
        let f = floor
        let answering = hops.filter { !$0.silent }.map(\.id)
        var best: (Int, Int, Double)?
        for (a, b) in zip(answering, answering.dropFirst()) {
            guard let fa = f[a], let fb = f[b] else { continue }
            let d = fb - fa
            if d > (best?.2 ?? 0) { best = (a, b, d) }
        }
        return best.map { (from: $0.0, to: $0.1, ms: $0.2) }
    }

    /// Plain sentences on what the trace shows.
    var findings: [String] {
        guard !hops.isEmpty else { return [] }
        var list: [String] = []
        let answering = hops.filter { !$0.silent }
        if reached, let last = hops.last {
            list.append("\(last.id) 段で相手に届きました（\(last.best.map { String(format: "%.0f ms", $0) } ?? "-")）。")
        } else if finished || message != nil, let lastAnswer = answering.last {
            list.append("\(lastAnswer.id) 段目（\(networkLabel(lastAnswer.ip))）より先から応答がありません。そこで止められているか、応答を返さない設定です。")
        }
        if let j = biggestJump, j.ms >= 8 {
            let from = hops.first { $0.id == j.from }, to = hops.first { $0.id == j.to }
            var s = String(format: "いちばん時間が増えるのは %d → %d 段目（+%.0f ms）", j.from, j.to, j.ms)
            let a = networkLabel(from?.ip), b = networkLabel(to?.ip)
            if a != b { s += "、\(a) から \(b) へ移るところ" }
            if let ca = from?.ip.flatMap({ networks[$0]?.country }), let cb = to?.ip.flatMap({ networks[$0]?.country }), ca != cb {
                s += "で、\(cb) へ出ています"
            }
            list.append(s + "。")
        }
        if let first = hops.first, let b = first.best, b > 20 {
            list.append(String(format: "最初のルーターまでで %.0f ms かかっています。Wi-Fi や LAN の中が遅い可能性があります。", b))
        }
        let lossy = answering.filter { $0.lost > 0 && $0.id != answering.last?.id }
        if lossy.count >= 3 && reached {
            list.append("途中で応答が欠ける段がありますが、相手には届いているので、途中のルーターが応答を後回しにしているだけです。")
        }
        if let note = hops.compactMap(\.note).first { list.append("途中で「\(note)」が返りました。") }
        return list
    }
}
