import Foundation

/// MAC address prefix → maker name, from Wireshark's "manuf" list. Downloaded once and kept in Application Support.
@MainActor
final class VendorDatabase {
    static let shared = VendorDatabase()
    private var table: [String: String] = [:]
    private(set) var failed = false
    private static let source = URL(string: "https://www.wireshark.org/download/automated/data/manuf")!

    private var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NetHunter", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("manuf.txt")
    }

    func loadIfNeeded() async {
        guard table.isEmpty else { return }
        failed = false
        let url = fileURL
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let age = (attrs?[.modificationDate] as? Date).map { Date().timeIntervalSince($0) } ?? .infinity
        if age > 60 * 60 * 24 * 30 {
            do {
                let (data, response) = try await URLSession.shared.data(from: Self.source)
                if (response as? HTTPURLResponse)?.statusCode == 200, data.count > 100_000 {
                    try data.write(to: url)
                }
            } catch {
                // fall back to the copy on disk, if any
            }
        }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            failed = true
            return
        }
        table = await Task.detached { Self.parse(text) }.value
        if table.isEmpty { failed = true }
    }

    nonisolated static func parse(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for line in text.split(separator: "\n") where !line.hasPrefix("#") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: true)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard fields.count >= 2 else { continue }
            let prefix = fields[0]
            guard prefix.count == 8, !prefix.contains("/") else { continue }   // 3-byte prefixes only
            let name = fields.count >= 3 ? fields[2] : fields[1]
            result[prefix.uppercased()] = name
        }
        return result
    }

    func lookup(_ mac: String) -> String? {
        let key = NetInfo.normalizeMAC(mac).uppercased().prefix(8)
        return table[String(key)]
    }

    /// True when the address is a random ("private") or locally assigned one, which has no maker.
    nonisolated static func isLocallyAdministered(_ mac: String) -> Bool {
        guard let first = mac.split(separator: ":").first, let byte = UInt8(first, radix: 16) else { return false }
        return byte & 0x02 != 0
    }
}
