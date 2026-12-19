import Foundation

struct DefaultRoute {
    var gateway: String?
    var interface: String?
}

struct InterfaceAddress {
    var name: String
    var address: UInt32   // IPv4, host byte order
    var netmask: UInt32

    var prefixLength: Int { netmask.nonzeroBitCount }
}

enum NetInfo {
    /// Reads the IPv4 default route (`route -n get default`).
    static func defaultRoute() async -> DefaultRoute {
        let result = await Shell.run("/sbin/route", ["-n", "get", "default"])
        var route = DefaultRoute()
        for line in result.output.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            if parts[0] == "gateway" { route.gateway = parts[1] }
            if parts[0] == "interface" { route.interface = parts[1] }
        }
        return route
    }

    /// The IPv4 address and netmask of an interface.
    static func ipv4(of interface: String) -> InterfaceAddress? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            let ifa = entry.pointee
            guard let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  String(cString: ifa.ifa_name) == interface,
                  let mask = ifa.ifa_netmask else { continue }
            let ip = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let nm = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            return InterfaceAddress(name: interface, address: ip, netmask: nm)
        }
        return nil
    }

    /// The MAC address of an interface (from its AF_LINK entry).
    static func macAddress(of interface: String) -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            let ifa = entry.pointee
            guard let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK),
                  String(cString: ifa.ifa_name) == interface else { continue }
            return addr.withMemoryRebound(to: sockaddr_dl.self, capacity: 1) { dl -> String? in
                let nameLen = Int(dl.pointee.sdl_nlen)
                let addrLen = Int(dl.pointee.sdl_alen)
                guard addrLen == 6 else { return nil }
                // sdl_data holds the name followed by the address and can run past the declared tuple.
                let base = UnsafeRawPointer(dl) + MemoryLayout<sockaddr_dl>.offset(of: \sockaddr_dl.sdl_data)! + nameLen
                return (0..<6).map { String(format: "%02x", base.load(fromByteOffset: $0, as: UInt8.self)) }
                    .joined(separator: ":")
            }
        }
        return nil
    }

    static func string(_ ip: UInt32) -> String {
        "\(ip >> 24 & 0xff).\(ip >> 16 & 0xff).\(ip >> 8 & 0xff).\(ip & 0xff)"
    }

    static func parse(_ text: String) -> UInt32? {
        let parts = text.split(separator: ".").compactMap { UInt32($0) }
        guard parts.count == 4, parts.allSatisfy({ $0 < 256 }) else { return nil }
        return parts[0] << 24 | parts[1] << 16 | parts[2] << 8 | parts[3]
    }

    /// Writes a MAC address as six two-digit groups ("0:1a:2b:..." → "00:1a:2b:...").
    static func normalizeMAC(_ mac: String) -> String {
        mac.split(separator: ":").map { $0.count == 1 ? "0" + $0 : String($0) }.joined(separator: ":").lowercased()
    }
}
