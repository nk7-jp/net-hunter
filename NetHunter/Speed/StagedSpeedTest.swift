import CoreLocation
import Foundation

// A speed test in steps like speed.cloudflare.com: single requests of growing size, one after another,
// each timed on its own, so every measurement can be shown.

struct StageSpec {
    let upload: Bool
    let bytes: Int
    let count: Int
}

enum StageStatus: Equatable {
    case waiting, running, done
    case skippedLarge   // an earlier stage already took a second per request
    case refused(Int)   // Cloudflare answered 403 / 429
    case failed

    var title: String {
        switch self {
        case .waiting: "待ち"
        case .running: "計測中"
        case .done: "済"
        case .skippedLarge: "省略（十分な大きさで測れた）"
        case .refused(let code): "省略（Cloudflare が \(code) を返した）"
        case .failed: "失敗"
        }
    }
}

struct StageRow: Identifiable {
    let id: Int
    let spec: StageSpec
    var status: StageStatus = .waiting
    var done = 0          // requests finished
    var mbps: [Double] = []   // requests long enough to count (10 ms or more)
    var longest = 0.0     // seconds, the slowest request of the stage

    var direction: String { spec.upload ? "上り" : "下り" }
    var sizeLabel: String { StageRow.sizeLabel(spec.bytes) }
    var median: Double? {
        guard !mbps.isEmpty else { return nil }
        let s = mbps.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    static func sizeLabel(_ bytes: Int) -> String {
        bytes >= 1_000_000 ? "\(bytes / 1_000_000) MB" : "\(bytes / 1_000) kB"
    }
}

struct RequestPoint: Identifiable {
    let id = UUID()
    let direction: String   // "下り" / "上り"
    let size: String        // stage label, e.g. "10 MB"
    let mbps: Double
}

struct LatencyPoint: Identifiable {
    let id = UUID()
    let seconds: Double
    let ms: Double
    let kind: String        // "待機中" / "下り中" / "上り中"
}

/// What Cloudflare says about this connection. Shown, never saved (except the colo).
struct ServerInfo {
    var colo: String?
    var country: String?
    var ip: String?
    var httpProtocol: String?
    var asn: String?
    var asName: String?

    var ipVersion: String? { ip.map { $0.contains(":") ? "IPv6" : "IPv4" } }
    var place: ColoPlace? { colo.flatMap { ColoPlace.table[$0] } }
}

struct ColoPlace {
    let city: String
    let latitude: Double
    let longitude: Double
    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }

    /// Cloudflare data centres near Japan (IATA code → city). Others show the code only.
    static let table: [String: ColoPlace] = [
        "NRT": .init(city: "東京", latitude: 35.68, longitude: 139.77),
        "HND": .init(city: "東京", latitude: 35.68, longitude: 139.77),
        "KIX": .init(city: "大阪", latitude: 34.69, longitude: 135.50),
        "ITM": .init(city: "大阪", latitude: 34.69, longitude: 135.50),
        "NGO": .init(city: "名古屋", latitude: 35.18, longitude: 136.91),
        "FUK": .init(city: "福岡", latitude: 33.59, longitude: 130.40),
        "OKA": .init(city: "那覇", latitude: 26.21, longitude: 127.68),
        "CTS": .init(city: "札幌", latitude: 43.06, longitude: 141.35),
        "ICN": .init(city: "ソウル", latitude: 37.57, longitude: 126.98),
        "PUS": .init(city: "釜山", latitude: 35.18, longitude: 129.08),
        "TPE": .init(city: "台北", latitude: 25.03, longitude: 121.57),
        "KHH": .init(city: "高雄", latitude: 22.63, longitude: 120.30),
        "HKG": .init(city: "香港", latitude: 22.32, longitude: 114.17),
        "MNL": .init(city: "マニラ", latitude: 14.60, longitude: 120.98),
        "SIN": .init(city: "シンガポール", latitude: 1.35, longitude: 103.82),
        "LAX": .init(city: "ロサンゼルス", latitude: 34.05, longitude: -118.24),
        "SJC": .init(city: "サンノゼ", latitude: 37.34, longitude: -121.89),
        "SEA": .init(city: "シアトル", latitude: 47.61, longitude: -122.33),
    ]
}

/// Runs single requests through a delegate, so the timing metrics are known when each one ends.
final class RequestRunner: NSObject, URLSessionDataDelegate {
    struct Outcome {
        var status: Int?
        var serverTiming: String?
        var metrics: URLSessionTaskTransactionMetrics?
        var received: Int64 = 0
        var error: Error?
    }

    private let lock = NSLock()
    private var outcomes: [Int: Outcome] = [:]
    private var waiters: [Int: CheckedContinuation<Outcome, Never>] = [:]

    func run(_ task: URLSessionTask) async -> Outcome {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                lock.lock()
                outcomes[task.taskIdentifier] = Outcome()
                waiters[task.taskIdentifier] = continuation
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private func update(_ task: URLSessionTask, _ change: (inout Outcome) -> Void) {
        lock.lock()
        if var o = outcomes[task.taskIdentifier] { change(&o); outcomes[task.taskIdentifier] = o }
        lock.unlock()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let http = response as? HTTPURLResponse
        update(dataTask) {
            $0.status = http?.statusCode
            $0.serverTiming = http?.value(forHTTPHeaderField: "Server-Timing")
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        update(dataTask) { $0.received += Int64(data.count) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        update(task) { $0.metrics = metrics.transactionMetrics.last }
    }

    // Called after the metrics callback.
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        var outcome = outcomes.removeValue(forKey: task.taskIdentifier) ?? Outcome()
        outcome.error = error
        let waiter = waiters.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        waiter?.resume(returning: outcome)
    }
}

/// Reads the device location once, only if location access was already given (never asks).
@Observable
@MainActor
final class LocationPeek: NSObject, CLLocationManagerDelegate {
    var coordinate: CLLocationCoordinate2D?
    var allowed = false
    private let manager = CLLocationManager()

    func refresh() {
        manager.delegate = self
        let status = manager.authorizationStatus
        allowed = status == .authorizedAlways || status == .authorized
        guard allowed else { coordinate = nil; return }
        if let last = manager.location { coordinate = last.coordinate }
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
        manager.requestLocation()
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let c = locations.last?.coordinate else { return }
        Task { @MainActor in self.coordinate = c }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}

/// Rough guidance from the results, like Cloudflare's "network quality score".
struct UsageHint: Identifiable {
    let id: String   // the use
    let grade: Int   // 0 悪い … 3 とても良い
    let reason: String

    static let gradeTitles = ["厳しい", "まあまあ", "良い", "とても良い"]
    var gradeTitle: String { Self.gradeTitles[grade] }

    static func from(_ r: SpeedResult) -> [UsageHint] {
        guard let down = r.downMbps, let up = r.upMbps, let lat = r.latencyMs else { return [] }
        let jit = r.jitterMs ?? 0
        let loaded = max(r.loadedDownLatencyMs ?? lat, r.loadedUpLatencyMs ?? lat)
        func grade(_ checks: [Bool]) -> Int { checks.firstIndex(of: true).map { 3 - $0 } ?? 0 }

        let video = grade([down >= 100 && loaded < 100, down >= 25, down >= 10])
        let game = grade([lat < 20 && jit < 5 && loaded < 50, lat < 50 && jit < 15 && loaded < 100, lat < 100 && jit < 30])
        let call = grade([up >= 10 && down >= 10 && lat < 30 && jit < 10, up >= 4 && lat < 60 && jit < 20, up >= 1.5 && lat < 150])
        return [
            UsageHint(id: "動画（4K）", grade: video, reason: String(format: "下り %.0f Mbps", down)),
            UsageHint(id: "オンラインゲーム", grade: game, reason: String(format: "応答 %.0f ms・ジッター %.1f ms・負荷時 %.0f ms", lat, jit, loaded)),
            UsageHint(id: "ビデオ通話", grade: call, reason: String(format: "上り %.0f Mbps・応答 %.0f ms", up, lat)),
        ]
    }
}

extension SpeedTestModel {
    /// Cloudflare's own order: small sizes first, alternating directions.
    static let stagePlan: [StageSpec] = [
        .init(upload: false, bytes: 100_000, count: 10),
        .init(upload: true, bytes: 100_000, count: 8),
        .init(upload: false, bytes: 1_000_000, count: 8),
        .init(upload: true, bytes: 1_000_000, count: 6),
        .init(upload: false, bytes: 10_000_000, count: 6),
        .init(upload: true, bytes: 10_000_000, count: 4),
        .init(upload: false, bytes: 25_000_000, count: 4),
        .init(upload: true, bytes: 25_000_000, count: 4),
        .init(upload: false, bytes: 99_000_000, count: 3),   // 100,000,000 is refused (403)
        .init(upload: true, bytes: 50_000_000, count: 3),
    ]

    /// GET /cdn-cgi/trace: colo, country, IP and HTTP version. (/meta answers 403 outside a browser.)
    func loadServerInfo() async {
        var request = URLRequest(url: URL(string: "https://speed.cloudflare.com/cdn-cgi/trace")!)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 10
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let text = String(data: data, encoding: .utf8) else { return }
        var fields: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2 { fields[parts[0]] = parts[1] }
        }
        serverInfo = ServerInfo(colo: fields["colo"], country: fields["loc"], ip: fields["ip"], httpProtocol: fields["http"])
        if current?.server == nil { current?.server = fields["colo"] }
        if let ip = fields["ip"], let (asn, name) = await ASNLookup.lookup(ip) {
            serverInfo?.asn = asn
            serverInfo?.asName = name
        }
    }

    func runStaged() async {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        let probeSession = URLSession(configuration: config)
        defer { probeSession.invalidateAndCancel() }

        let runner = RequestRunner()
        let loadConfig = URLSessionConfiguration.ephemeral
        loadConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
        loadConfig.httpMaximumConnectionsPerHost = 1
        loadConfig.timeoutIntervalForRequest = 30
        let session = URLSession(configuration: loadConfig, delegate: runner, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let start = Date()
        await loadServerInfo()

        // 1. idle latency
        phase = .latency
        var idle: [Double] = []
        for i in 0..<20 {
            if Task.isCancelled { return }
            do {
                let (ms, colo) = try await probe(probeSession)
                if let colo { current?.server = colo }
                if i == 0 { continue }   // includes connection setup
                idle.append(ms)
                latencyPoints.append(LatencyPoint(seconds: Date().timeIntervalSince(start), ms: ms, kind: "待機中"))
            } catch let error as SpeedError {
                phase = .failed(error.message); return
            } catch {
                phase = .failed("Cloudflare につながりませんでした（\(error.localizedDescription)）"); return
            }
        }
        current?.latencyMs = median(idle)
        current?.jitterMs = jitter(idle)
        let idleRTT = (median(idle) ?? 0) / 1000

        // latency under load, measured on its own connection while the stages run
        loadKind = "下り中"
        let prober = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(400))
                guard let self, !Task.isCancelled else { return }
                if let (ms, _) = try? await self.probe(probeSession) {
                    self.latencyPoints.append(LatencyPoint(seconds: Date().timeIntervalSince(start), ms: ms, kind: self.loadKind))
                }
            }
        }
        defer { prober.cancel() }

        // 2. stages
        var finished: Set<Bool> = []   // directions that need no bigger sizes
        for index in stages.indices {
            let spec = stages[index].spec
            let direction = stages[index].direction
            if Task.isCancelled { return }
            if finished.contains(spec.upload) {
                if case .waiting = stages[index].status { stages[index].status = .skippedLarge }
                continue
            }
            loadKind = spec.upload ? "上り中" : "下り中"
            stages[index].status = .running
            let body = spec.upload ? Data(count: spec.bytes) : Data()
            for n in 0..<spec.count {
                if Task.isCancelled { return }
                phase = .stage("\(direction) \(stages[index].sizeLabel)（\(n + 1)/\(spec.count)）")
                let task: URLSessionTask
                if spec.upload {
                    var request = URLRequest(url: URL(string: "https://speed.cloudflare.com/__up")!)
                    request.httpMethod = "POST"
                    request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                    task = session.uploadTask(with: request, from: body)
                } else {
                    task = session.dataTask(with: URL(string: "https://speed.cloudflare.com/__down?bytes=\(spec.bytes)")!)
                }
                let outcome = await runner.run(task)
                if Task.isCancelled { return }
                if let code = outcome.status, code == 403 || code == 429 {
                    stages[index].status = .refused(code)
                    break
                }
                guard outcome.error == nil, outcome.status == 200, let m = outcome.metrics else {
                    stages[index].status = .failed
                    break
                }
                stages[index].done = n + 1
                guard let seconds = transferSeconds(upload: spec.upload, m, serverTiming: outcome.serverTiming, idleRTT: idleRTT)
                else { continue }
                stages[index].longest = max(stages[index].longest, seconds)
                guard seconds >= 0.01 else { continue }   // too short to time reliably
                let mbps = Double(spec.bytes) * 8 / seconds / 1_000_000
                stages[index].mbps.append(mbps)
                requestPoints.append(RequestPoint(direction: direction, size: stages[index].sizeLabel, mbps: mbps))
                // the running result: 90th percentile of every counted request in this direction
                let all = requestPoints.filter { $0.direction == direction }.map(\.mbps)
                if spec.upload { current?.upMbps = percentile(all, 0.9) } else { current?.downMbps = percentile(all, 0.9) }
            }
            if stages[index].status == .running { stages[index].status = .done }
            if stages[index].longest >= 1 { finished.insert(spec.upload) }
        }
        prober.cancel()

        let downLoaded = latencyPoints.filter { $0.kind == "下り中" }.map(\.ms)
        let upLoaded = latencyPoints.filter { $0.kind == "上り中" }.map(\.ms)
        current?.loadedDownLatencyMs = median(downLoaded)
        current?.loadedUpLatencyMs = median(upLoaded)
        if current?.downMbps == nil || current?.upMbps == nil {
            let refused = stages.contains { if case .refused = $0.status { true } else { false } }
            phase = .failed(refused ? "Cloudflare に計測を止められました。少し待ってからもう一度試してください。"
                                    : "\(current?.downMbps == nil ? "下り" : "上り")を測れませんでした")
            return
        }
        phase = .done
    }

    /// Download: first to last byte of the body. Upload: the server's own receive time (Server-Timing
    /// cfSpeedWorker), else request start to first response byte minus one round trip.
    private func transferSeconds(upload: Bool, _ m: URLSessionTaskTransactionMetrics, serverTiming: String?, idleRTT: Double) -> Double? {
        if upload {
            if let timing = serverTiming, let range = timing.range(of: "cfSpeedWorker;dur=") {
                let digits = timing[range.upperBound...].prefix { $0.isNumber || $0 == "." }
                if let ms = Double(digits) { return ms / 1000 }
            }
            guard let a = m.requestStartDate, let b = m.responseStartDate else { return nil }
            return b.timeIntervalSince(a) - idleRTT
        }
        guard let a = m.responseStartDate, let b = m.responseEndDate else { return nil }
        return b.timeIntervalSince(a)
    }

    func percentile(_ values: [Double], _ p: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let s = values.sorted()
        let rank = p * Double(s.count - 1)
        let lo = Int(rank.rounded(.down)), hi = Int(rank.rounded(.up))
        return s[lo] + (s[hi] - s[lo]) * (rank - Double(lo))
    }
}
