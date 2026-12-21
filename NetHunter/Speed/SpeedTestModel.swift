import Foundation

enum SpeedEngine: String, CaseIterable, Identifiable, Codable {
    case staged, cloudflare, apple
    var id: String { rawValue }
    var title: String {
        switch self {
        case .staged: "Cloudflare（段階式）"
        case .cloudflare: "Cloudflare（並列）"
        case .apple: "Apple（networkQuality）"
        }
    }
}

enum SpeedPhase: Equatable {
    case idle, latency, download, upload, apple, done
    case stage(String)   // e.g. "下り 10 MB（3/6）"
    case failed(String)

    var title: String {
        switch self {
        case .idle: "待機中"
        case .latency: "応答時間を測っています"
        case .download: "下りを測っています"
        case .upload: "上りを測っています"
        case .apple: "networkQuality で測っています（20秒ほど）"
        case .stage(let step): "\(step)を測っています"
        case .done: "完了"
        case .failed(let message): message
        }
    }
}

struct ThroughputPoint: Identifiable {
    let id = UUID()
    let seconds: Double
    let mbps: Double
    let direction: String   // "下り" / "上り"
}

struct SpeedResult: Identifiable, Codable {
    var id = UUID()
    var date = Date()
    var engine: SpeedEngine
    var downMbps: Double?
    var upMbps: Double?
    var latencyMs: Double?
    var jitterMs: Double?
    var loadedDownLatencyMs: Double?
    var loadedUpLatencyMs: Double?
    var responsivenessRPM: Double?
    var server: String?
    var ssid: String?
    var rssi: Int?
    var channel: Int?
    var band: String?
}

/// Counts bytes moving through a URLSession from its delegate callbacks.
final class ByteCounter: NSObject, URLSessionDataDelegate, URLSessionTaskDelegate {
    private let lock = NSLock()
    private var bytes: Int64 = 0
    private var status: Int?
    var lastStatus: Int? {
        lock.lock(); defer { lock.unlock() }
        return status
    }

    var total: Int64 {
        lock.lock(); defer { lock.unlock() }
        return bytes
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock(); bytes += Int64(data.count); lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        lock.lock(); bytes += bytesSent; lock.unlock()
    }

    private var waiters: [Int: CheckedContinuation<Void, Never>] = [:]

    /// Starts a task and waits until it finishes (the delegate sees its bytes as they move).
    func run(_ task: URLSessionTask) async {
        await withCheckedContinuation { continuation in
            lock.lock(); waiters[task.taskIdentifier] = continuation; lock.unlock()
            task.resume()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let waiter = waiters.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        waiter?.resume()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let code = (response as? HTTPURLResponse)?.statusCode
        lock.lock()
        if status != 403 && status != 429 { status = code }   // keep a refusal once seen
        lock.unlock()
        completionHandler(.allow)
    }
}

@Observable
@MainActor
final class SpeedTestModel {
    var engine: SpeedEngine = .staged
    var phase: SpeedPhase = .idle
    var points: [ThroughputPoint] = []
    var current: SpeedResult?
    var liveMbps: Double?
    var history: [SpeedResult] = []
    // staged test
    var stages: [StageRow] = []
    var requestPoints: [RequestPoint] = []
    var latencyPoints: [LatencyPoint] = []
    var serverInfo: ServerInfo?
    var loadKind = "下り中"   // what the latency probes are measuring under

    private var task: Task<Void, Never>?
    private let base = "https://speed.cloudflare.com"
    private let historyKey = "speedHistory"

    var running: Bool {
        switch phase {
        case .latency, .download, .upload, .apple, .stage: true
        default: false
        }
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: historyKey),
           let saved = try? JSONDecoder().decode([SpeedResult].self, from: data) {
            history = saved
        }
    }

    func start(wifi: CurrentWiFi, isScanning: @escaping () -> Bool = { false }, pauseScans: @escaping (Bool) -> Void) {
        guard !running else { return }
        points = []
        liveMbps = nil
        requestPoints = []
        latencyPoints = []
        stages = engine == .staged ? Self.stagePlan.enumerated().map { StageRow(id: $0.offset, spec: $0.element) } : []
        var result = SpeedResult(engine: engine)
        if wifi.connected {
            result.ssid = wifi.ssid
            result.rssi = wifi.rssi
            result.channel = wifi.channel
            result.band = wifi.band.rawValue
        }
        current = result
        pauseScans(true)
        task = Task {
            defer { pauseScans(false) }
            // A Wi-Fi scan takes the radio off the network for a few seconds; let one in progress finish first.
            var waited = 0
            while isScanning() && waited < 80 {
                phase = .latency
                try? await Task.sleep(for: .milliseconds(100))
                waited += 1
            }
            if waited > 0 { try? await Task.sleep(for: .seconds(1)) }
            switch engine {
            case .staged: await runStaged()
            case .cloudflare: await loadServerInfo(); await runCloudflare()
            case .apple: await runApple()
            }
            if case .done = phase, let r = current {
                history.insert(r, at: 0)
                if history.count > 200 { history.removeLast(history.count - 200) }
                save()
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        for i in stages.indices where stages[i].status == .running {
            stages[i].status = .failed
        }
        phase = .failed("中止しました")
    }

    func deleteHistory(_ ids: Set<SpeedResult.ID>) {
        history.removeAll { ids.contains($0.id) }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(history) { UserDefaults.standard.set(data, forKey: historyKey) }
    }

    // MARK: - Cloudflare

    private func runCloudflare() async {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpMaximumConnectionsPerHost = 8
        config.timeoutIntervalForRequest = 15
        let probeSession = URLSession(configuration: config)
        defer { probeSession.invalidateAndCancel() }

        // 1. idle latency
        phase = .latency
        var samples: [Double] = []
        for i in 0..<20 {
            if Task.isCancelled { return }
            do {
                let (ms, colo) = try await probe(probeSession)
                if i > 0 { samples.append(ms) }   // the first one includes connection setup
                if let colo { current?.server = colo }
            } catch let error as SpeedError {
                phase = .failed(error.message)
                return
            } catch {
                phase = .failed("Cloudflare につながりませんでした（\(error.localizedDescription)）")
                return
            }
        }
        current?.latencyMs = median(samples)
        current?.jitterMs = jitter(samples)

        // 2. download
        phase = .download
        guard let down = await transfer(upload: false, probeSession: probeSession) else { return }
        current?.downMbps = down.mbps
        current?.loadedDownLatencyMs = down.loadedLatency

        // 3. upload
        phase = .upload
        guard let up = await transfer(upload: true, probeSession: probeSession) else { return }
        current?.upMbps = up.mbps
        current?.loadedUpLatencyMs = up.loadedLatency
        liveMbps = nil
        phase = .done
    }

    struct SpeedError: Error { let message: String }

    /// One empty request; returns the round trip without the server's own processing time.
    func probe(_ session: URLSession) async throws -> (Double, String?) {
        let url = URL(string: "\(base)/__down?bytes=0")!
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let start = Date()
        let (_, response) = try await session.data(for: request)
        var ms = Date().timeIntervalSince(start) * 1000
        guard let http = response as? HTTPURLResponse else { throw SpeedError(message: "応答がおかしいです") }
        if http.statusCode == 429 { throw SpeedError(message: "Cloudflare から回数制限を受けました。少し待ってからもう一度試してください。") }
        if http.statusCode != 200 { throw SpeedError(message: "Cloudflare が \(http.statusCode) を返しました") }
        // "cfSpeedEdge;dur=2, cfSpeedWorker;dur=26"
        if let timing = http.value(forHTTPHeaderField: "Server-Timing") {
            let durations = timing.components(separatedBy: "dur=").dropFirst()
                .compactMap { Double($0.prefix { $0.isNumber || $0 == "." }) }
            if let server = durations.max(), server < ms { ms -= server }
        }
        let colo = http.value(forHTTPHeaderField: "cf-meta-colo")
            ?? http.value(forHTTPHeaderField: "cf-ray").flatMap { $0.split(separator: "-").last.map(String.init) }
        return (ms, colo)
    }

    /// Runs parallel transfers for a fixed time and returns the steady-state speed and the latency under load.
    private func transfer(upload: Bool, probeSession: URLSession) async -> (mbps: Double, loadedLatency: Double?)? {
        let duration = 10.0, rampUp = 2.0, streams = upload ? 4 : 6
        let counter = ByteCounter()
        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = streams
        config.timeoutIntervalForRequest = 20
        let session = URLSession(configuration: config, delegate: counter, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let direction = upload ? "上り" : "下り"
        let body = Data(count: 2_000_000)   // small bodies keep the upload flowing evenly
        let start = Date()

        // workers: keep requesting until time is up
        let workers = Task.detached { [base] in
            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<streams {
                    group.addTask {
                        while !Task.isCancelled && Date().timeIntervalSince(start) < duration {
                            // Delegate-driven tasks, so the counter sees bytes as they move.
                            if upload {
                                var request = URLRequest(url: URL(string: "\(base)/__up")!)
                                request.httpMethod = "POST"
                                request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                                await counter.run(session.uploadTask(with: request, from: body))
                            } else {
                                let url = URL(string: "\(base)/__down?bytes=25000000")!
                                await counter.run(session.dataTask(with: url))
                            }
                            if let status = counter.lastStatus, status == 403 || status == 429 { break }
                        }
                    }
                }
            }
        }

        // sample throughput and latency while the workers run
        var lastBytes: Int64 = 0
        var lastTime = 0.0
        var steady: [Double] = []
        var loaded: [Double] = []
        var nextProbe = 0.5
        while Date().timeIntervalSince(start) < duration {
            if Task.isCancelled { workers.cancel(); return nil }
            try? await Task.sleep(for: .milliseconds(250))
            let t = Date().timeIntervalSince(start)
            let bytes = counter.total
            let mbps = Double(bytes - lastBytes) * 8 / (t - lastTime) / 1_000_000
            lastBytes = bytes
            lastTime = t
            points.append(ThroughputPoint(seconds: t, mbps: mbps, direction: direction))
            liveMbps = mbps
            if t > rampUp { steady.append(mbps) }
            if t >= nextProbe {
                nextProbe = t + 0.5
                if let r = try? await probe(probeSession) { loaded.append(r.0) }
            }
        }
        workers.cancel()
        if let status = counter.lastStatus, status == 403 || status == 429 {
            phase = .failed("Cloudflare に計測を止められました（\(status)）。少し待ってからもう一度試してください。")
            return nil
        }
        guard !steady.isEmpty else {
            phase = .failed("\(direction)の計測ができませんでした")
            return nil
        }
        // Average of the steady part, ignoring the slowest tenth (brief stalls).
        let sorted = steady.sorted()
        let kept = sorted.dropFirst(sorted.count / 10)
        return (kept.reduce(0, +) / Double(kept.count), median(loaded))
    }

    // MARK: - Apple networkQuality

    private func runApple() async {
        phase = .apple
        let result = await Shell.run("/usr/bin/networkQuality", ["-c"])
        if Task.isCancelled { return }
        guard let start = result.output.firstIndex(of: "{"),
              let data = String(result.output[start...]).data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            phase = .failed("networkQuality の結果を読めませんでした")
            return
        }
        func number(_ key: String) -> Double? { (json[key] as? NSNumber)?.doubleValue }
        current?.downMbps = number("dl_throughput").map { $0 / 1_000_000 }
        current?.upMbps = number("ul_throughput").map { $0 / 1_000_000 }
        current?.latencyMs = number("base_rtt")
        current?.responsivenessRPM = number("responsiveness") ?? number("dl_responsiveness")
        if let rpm = number("dl_responsiveness"), rpm > 0 { current?.loadedDownLatencyMs = 60_000 / rpm }
        if let rpm = number("ul_responsiveness"), rpm > 0 { current?.loadedUpLatencyMs = 60_000 / rpm }
        current?.server = "Apple"
        phase = .done
    }

    // MARK: - helpers

    func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let s = values.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    func jitter(_ values: [Double]) -> Double? {
        guard values.count > 1 else { return nil }
        return zip(values.dropFirst(), values).map { abs($0 - $1) }.reduce(0, +) / Double(values.count - 1)
    }
}
