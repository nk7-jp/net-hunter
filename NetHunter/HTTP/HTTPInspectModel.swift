import Foundation
import Security

struct HTTPHop: Identifiable {
    let id = UUID()
    let url: URL
    var status: Int?
    var location: String?
    var headers: [(String, String)] = []
    var protocolName: String?
    var remoteAddress: String?
    var tlsVersion: String?
    var cipher: String?
    var reusedConnection = false
    var dnsMs: Double?
    var connectMs: Double?
    var tlsMs: Double?
    var waitMs: Double?       // request sent → first byte back
    var totalMs: Double?
    var bodyBytes = 0
    var error: String?

    func header(_ name: String) -> String? { headers.first { $0.0.lowercased() == name.lowercased() }?.1 }
}

struct CertInfo: Identifiable {
    let id = UUID()
    var subject: String
    var issuer: String?
    var organization: String?
    var notBefore: Date?
    var notAfter: Date?
    var altNames: [String] = []
    var key: String?
    var daysLeft: Int? { notAfter.map { Int($0.timeIntervalSinceNow / 86_400) } }
}

/// Collects certificates and timing for each request in a redirect chain.
final class InspectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    var certificates: [CertInfo] = []
    var trustError: String?
    var trusted: Bool?
    var metrics: URLSessionTaskMetrics?

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil   // follow redirects one by one, so each gets its own row
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge)
        async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            var error: CFError?
            trusted = SecTrustEvaluateWithError(trust, &error)
            trustError = error.map { CFErrorCopyDescription($0) as String }
            let chain = (SecTrustCopyCertificateChain(trust) as? [SecCertificate]) ?? []
            certificates = chain.map(CertificateReader.read)
        }
        return (.performDefaultHandling, nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        self.metrics = metrics
    }
}

enum CertificateReader {
    static func read(_ cert: SecCertificate) -> CertInfo {
        var info = CertInfo(subject: (SecCertificateCopySubjectSummary(cert) as String?) ?? "?")
        let keys = [kSecOIDX509V1ValidityNotBefore, kSecOIDX509V1ValidityNotAfter, kSecOIDSubjectAltName,
                    kSecOIDX509V1IssuerName, kSecOIDX509V1SubjectName] as CFArray
        if let values = SecCertificateCopyValues(cert, keys, nil) as? [String: Any] {
            func value(_ oid: CFString) -> Any? { (values[oid as String] as? [String: Any])?[kSecPropertyKeyValue as String] }
            if let n = value(kSecOIDX509V1ValidityNotBefore) as? NSNumber { info.notBefore = Date(timeIntervalSinceReferenceDate: n.doubleValue) }
            if let n = value(kSecOIDX509V1ValidityNotAfter) as? NSNumber { info.notAfter = Date(timeIntervalSinceReferenceDate: n.doubleValue) }
            if let names = value(kSecOIDSubjectAltName) as? [[String: Any]] {
                info.altNames = names.compactMap { entry in
                    let label = entry[kSecPropertyKeyLabel as String] as? String ?? ""
                    return label.contains("DNS") || label.contains("IP") ? entry[kSecPropertyKeyValue as String] as? String : nil
                }
            }
            func part(_ list: Any?, _ oid: CFString) -> String? {
                (list as? [[String: Any]])?.first { ($0[kSecPropertyKeyLabel as String] as? String) == oid as String }?[kSecPropertyKeyValue as String] as? String
            }
            let issuer = value(kSecOIDX509V1IssuerName)
            info.issuer = [part(issuer, kSecOIDOrganizationName), part(issuer, kSecOIDCommonName)].compactMap { $0 }.joined(separator: " / ")
            info.organization = part(value(kSecOIDX509V1SubjectName), kSecOIDOrganizationName)
        }
        if let key = SecCertificateCopyKey(cert), let attrs = SecKeyCopyAttributes(key) as? [String: Any] {
            let type = attrs[kSecAttrKeyType as String] as? String
            let bits = attrs[kSecAttrKeySizeInBits as String] as? Int
            let name = type == (kSecAttrKeyTypeRSA as String) ? "RSA" : type == (kSecAttrKeyTypeECSECPrimeRandom as String) ? "ECDSA" : "鍵"
            info.key = bits.map { "\(name) \($0) ビット" } ?? name
        }
        return info
    }
}

@Observable
@MainActor
final class HTTPInspectModel {
    var urlText = ""
    var hops: [HTTPHop] = []
    var certificates: [CertInfo] = []
    var trusted: Bool?
    var trustError: String?
    var running = false
    var message: String?

    func run() async {
        guard !running else { return }
        var text = urlText.trimmingCharacters(in: .whitespaces)
        if !text.contains("://") { text = "https://" + text }
        guard var url = URL(string: text), url.host != nil else {
            message = "URL が読めません"
            return
        }
        running = true
        defer { running = false }
        message = nil
        hops = []
        certificates = []
        trusted = nil
        trustError = nil

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.urlCache = nil
        config.httpCookieStorage = nil
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        for _ in 0..<10 {
            var request = URLRequest(url: url)
            request.setValue("NetHunter", forHTTPHeaderField: "User-Agent")
            let delegate = InspectDelegate()
            var hop = HTTPHop(url: url)
            do {
                let (data, response) = try await session.data(for: request, delegate: delegate)
                hop.bodyBytes = data.count
                if let http = response as? HTTPURLResponse {
                    hop.status = http.statusCode
                    hop.headers = http.allHeaderFields.compactMap { k, v in
                        guard let k = k as? String else { return nil }
                        return (k, "\(v)")
                    }.sorted { $0.0.lowercased() < $1.0.lowercased() }
                    hop.location = http.value(forHTTPHeaderField: "Location")
                }
            } catch {
                hop.error = error.localizedDescription
            }
            if let t = delegate.metrics?.transactionMetrics.last { Self.apply(t, to: &hop) }
            if !delegate.certificates.isEmpty {   // the last page that showed a certificate
                certificates = delegate.certificates
                trusted = delegate.trusted
                trustError = delegate.trustError
            }
            hops.append(hop)

            guard let status = hop.status, (300..<400).contains(status), let loc = hop.location,
                  let next = URL(string: loc, relativeTo: url)?.absoluteURL else { break }
            url = next
        }
        if hops.count == 10 { message = "転送が 10 回を超えたので止めました" }
    }

    nonisolated static func apply(_ t: URLSessionTaskTransactionMetrics, to hop: inout HTTPHop) {
        func ms(_ a: Date?, _ b: Date?) -> Double? {
            guard let a, let b else { return nil }
            return b.timeIntervalSince(a) * 1000
        }
        hop.protocolName = t.networkProtocolName.map { $0 == "h2" ? "HTTP/2" : $0 == "h3" ? "HTTP/3" : $0.uppercased() }
        hop.remoteAddress = t.remoteAddress.map { a in t.remotePort.map { a.contains(":") ? "[\(a)]:\($0)" : "\(a):\($0)" } ?? a }
        hop.reusedConnection = t.isReusedConnection
        hop.dnsMs = ms(t.domainLookupStartDate, t.domainLookupEndDate)
        hop.connectMs = ms(t.connectStartDate, t.secureConnectionStartDate ?? t.connectEndDate)
        hop.tlsMs = ms(t.secureConnectionStartDate, t.secureConnectionEndDate)
        hop.waitMs = ms(t.requestStartDate, t.responseStartDate)
        hop.totalMs = ms(t.fetchStartDate, t.responseEndDate)
        if let v = t.negotiatedTLSProtocolVersion {
            switch v {
            case .TLSv13: hop.tlsVersion = "TLS 1.3"
            case .TLSv12: hop.tlsVersion = "TLS 1.2"
            case .TLSv11: hop.tlsVersion = "TLS 1.1（古い）"
            case .TLSv10: hop.tlsVersion = "TLS 1.0（古い）"
            default: hop.tlsVersion = "TLS（\(v.rawValue)）"
            }
        }
        if let c = t.negotiatedTLSCipherSuite {
            switch c.rawValue {
            case 0x1301: hop.cipher = "AES-128-GCM"
            case 0x1302: hop.cipher = "AES-256-GCM"
            case 0x1303: hop.cipher = "ChaCha20-Poly1305"
            case 0xC02B, 0xC02F: hop.cipher = "ECDHE AES-128-GCM"
            case 0xC02C, 0xC030: hop.cipher = "ECDHE AES-256-GCM"
            case 0xCCA8, 0xCCA9: hop.cipher = "ECDHE ChaCha20-Poly1305"
            default: hop.cipher = String(format: "0x%04X", c.rawValue)
            }
        }
    }

    /// Security-related response headers on the final page.
    var securityHeaders: [(name: String, present: Bool, note: String)] {
        guard let last = hops.last, last.status != nil else { return [] }
        return [
            ("Strict-Transport-Security", last.header("Strict-Transport-Security") != nil, "HTTPS を強制（HSTS）"),
            ("Content-Security-Policy", last.header("Content-Security-Policy") != nil, "読み込める中身を制限"),
            ("X-Content-Type-Options", last.header("X-Content-Type-Options") != nil, "種類の取り違えを防ぐ"),
            ("X-Frame-Options", last.header("X-Frame-Options") != nil || (last.header("Content-Security-Policy")?.contains("frame-ancestors") ?? false), "他サイトへの埋め込みを防ぐ"),
            ("Referrer-Policy", last.header("Referrer-Policy") != nil, "参照元の送り方"),
            ("Permissions-Policy", last.header("Permissions-Policy") != nil, "カメラ等の機能の許可"),
        ]
    }
}
