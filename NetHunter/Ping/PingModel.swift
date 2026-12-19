import Foundation

struct PingSample: Identifiable {
    let id: Int          // icmp_seq
    let time: Date
    let ms: Double?      // nil = timeout
}

@Observable
@MainActor
final class PingModel {
    var host = "1.1.1.1"
    var interval = 1.0
    var samples: [PingSample] = []
    var running = false
    var log: [String] = []
    var gateway: String?
    var resolvedAddress: String?

    private var process: StreamingProcess?
    private var lastSeq = -1
    private let limit = 900

    init() {
        Task { gateway = await NetInfo.defaultRoute().gateway }
    }

    var received: [Double] { samples.compactMap(\.ms) }
    var sent: Int { samples.count }
    var lossPercent: Double { sent == 0 ? 0 : Double(sent - received.count) / Double(sent) * 100 }
    var minMs: Double? { received.min() }
    var maxMs: Double? { received.max() }
    var avgMs: Double? { received.isEmpty ? nil : received.reduce(0, +) / Double(received.count) }
    /// Mean difference between consecutive replies.
    var jitterMs: Double? {
        let r = received
        guard r.count > 1 else { return nil }
        return zip(r.dropFirst(), r).map { abs($0 - $1) }.reduce(0, +) / Double(r.count - 1)
    }
    var lastMs: Double? { samples.last?.ms }

    func start() {
        stop()
        let target = host.trimmingCharacters(in: .whitespaces)
        guard !target.isEmpty else { return }
        samples = []
        log = []
        lastSeq = -1
        resolvedAddress = nil
        let p = StreamingProcess(
            path: "/sbin/ping",
            arguments: ["-i", String(interval), target],
            onLine: { [weak self] line in self?.handle(line) },
            onExit: { [weak self] _ in self?.running = false })
        do {
            try p.start()
            process = p
            running = true
        } catch {
            log.append(error.localizedDescription)
        }
    }

    func stop() {
        process?.stop()
        process = nil
        running = false
    }

    private func handle(_ line: String) {
        log.append(line)
        if log.count > 400 { log.removeFirst(log.count - 400) }

        if line.hasPrefix("PING "), let open = line.firstIndex(of: "("), let close = line.firstIndex(of: ")") {
            resolvedAddress = String(line[line.index(after: open)..<close])
        }
        if let seq = Self.number(after: "icmp_seq=", in: line) {
            let s = Int(seq)
            if line.contains("Request timeout") {
                append(PingSample(id: s, time: Date(), ms: nil))
            } else if let ms = Self.number(after: "time=", in: line) {
                append(PingSample(id: s, time: Date(), ms: ms))
            }
        } else if line.hasPrefix("Request timeout for icmp_seq "),
                  let s = Int(line.dropFirst("Request timeout for icmp_seq ".count)) {
            append(PingSample(id: s, time: Date(), ms: nil))
        }
    }

    private func append(_ sample: PingSample) {
        guard sample.id > lastSeq else { return }   // ignore late duplicates
        lastSeq = sample.id
        samples.append(sample)
        if samples.count > limit { samples.removeFirst(samples.count - limit) }
    }

    static func number(after key: String, in line: String) -> Double? {
        guard let r = line.range(of: key) else { return nil }
        let digits = line[r.upperBound...].prefix { $0.isNumber || $0 == "." }
        return Double(digits)
    }
}
