import Foundation

/// What one device announces with Bonjour (mDNS): its service types, names and TXT details.
struct BonjourInfo {
    var names: [String] = []          // service instance names, e.g. "テレビ", "Canon GX7100 series"
    var types: Set<String> = []       // e.g. "_googlecast", "_ipp"
    var txt: [String: String] = [:]   // merged TXT records (fn, md, ty, model, am …)
    var hostName: String?

    /// The friendliest name it gives itself.
    var displayName: String? { txt["fn"] ?? txt["n"] ?? names.first }

    /// The model it reports, if any.
    var model: String? { txt["md"] ?? txt["ty"] ?? txt["model"] ?? txt["am"] ?? txt["product"].map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "()")) } }
}

/// Browses a fixed list of Bonjour service types for a few seconds and resolves each service to its IPv4 address.
@MainActor
final class BonjourScanner: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    static let serviceTypes = [
        "_airplay._tcp.", "_raop._tcp.", "_companion-link._tcp.", "_apple-mobdev2._tcp.", "_hap._tcp.",
        "_googlecast._tcp.", "_spotify-connect._tcp.", "_ipp._tcp.", "_ipps._tcp.", "_printer._tcp.",
        "_pdl-datastream._tcp.", "_uscan._tcp.", "_scanner._tcp.", "_http._tcp.", "_smb._tcp.", "_afpovertcp._tcp.",
        "_ssh._tcp.", "_sftp-ssh._tcp.", "_device-info._tcp.", "_homekit._tcp.", "_matter._tcp.", "_matterc._udp.",
        "_sonos._tcp.", "_amzn-wplay._tcp.", "_nvstream._tcp.", "_workstation._tcp.", "_rdlink._tcp.", "_mqtt._tcp.",
    ]

    private var browsers: [NetServiceBrowser] = []
    private var services: [NetService] = []
    private var results: [UInt32: BonjourInfo] = [:]

    func scan(seconds: Double = 5) async -> [UInt32: BonjourInfo] {
        results = [:]
        services = []
        browsers = Self.serviceTypes.map { type in
            let browser = NetServiceBrowser()
            browser.delegate = self
            browser.searchForServices(ofType: type, inDomain: "local.")
            return browser
        }
        try? await Task.sleep(for: .seconds(seconds))
        browsers.forEach { $0.stop() }
        services.forEach { $0.stop() }
        browsers = []
        services = []
        return results
    }

    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        MainActor.assumeIsolated {
            services.append(service)
            service.delegate = self
            service.resolve(withTimeout: 4)
        }
    }

    nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
        MainActor.assumeIsolated { record(sender) }
    }

    private func record(_ service: NetService) {
        let ips = (service.addresses ?? []).compactMap { data -> UInt32? in
            data.withUnsafeBytes { raw -> UInt32? in
                guard raw.count >= 8, raw[1] == UInt8(AF_INET) else { return nil }
                return UInt32(raw[4]) << 24 | UInt32(raw[5]) << 16 | UInt32(raw[6]) << 8 | UInt32(raw[7])
            }
        }
        guard !ips.isEmpty else { return }
        var txt: [String: String] = [:]
        if let data = service.txtRecordData() {
            for (key, value) in NetService.dictionary(fromTXTRecord: data) {
                if let s = String(data: value, encoding: .utf8), !s.isEmpty { txt[key.lowercased()] = s }
            }
        }
        let type = service.type.split(separator: ".").first.map(String.init) ?? service.type
        for ip in Set(ips) {
            var info = results[ip] ?? BonjourInfo()
            info.types.insert(type)
            // _apple-mobdev2 names are "MAC@address" identifiers and _raop ones "MAC@Name"; keep only real names.
            var name: String? = service.name
            if type == "_apple-mobdev2" || type == "_companion-link" && service.name.contains("@") { name = nil }
            if type == "_raop", let at = service.name.firstIndex(of: "@") { name = String(service.name[service.name.index(after: at)...]) }
            if let name, !name.isEmpty, !info.names.contains(name) { info.names.append(name) }
            info.txt.merge(txt) { old, _ in old }
            info.hostName = info.hostName ?? service.hostName
            results[ip] = info
        }
    }
}
