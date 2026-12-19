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

    /// The kernel's ARP table (IPv4 → MAC) for one interface, read with sysctl.
    /// Running /usr/sbin/arp from inside the app returns nothing on recent macOS, so this reads the table directly.
    static func arpTable(interface: String) -> [UInt32: String] {
        let wantedIndex = if_nametoindex(interface)
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, AF_INET, NET_RT_FLAGS, 0x400 /* RTF_LLINFO */]
        var length = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &length, nil, 0) == 0, length > 0 else { return [:] }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &length, nil, 0) == 0 else { return [:] }

        var table: [UInt32: String] = [:]
        let headerSize = MemoryLayout<rt_msghdr>.size
        buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset + headerSize <= length {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: rt_msghdr.self)
                let messageLength = Int(header.rtm_msglen)
                guard messageLength > 0 else { break }
                defer { offset += messageLength }
                guard offset + messageLength <= length else { break }

                // sockaddr_inarp: len, family, port(2), address(4)
                let inOffset = offset + headerSize
                let inLength = Int(raw[inOffset])
                guard raw[inOffset + 1] == UInt8(AF_INET) else { continue }
                let ip = UInt32(raw[inOffset + 4]) << 24 | UInt32(raw[inOffset + 5]) << 16
                    | UInt32(raw[inOffset + 6]) << 8 | UInt32(raw[inOffset + 7])

                // sockaddr_dl follows, aligned to 4 bytes: len, family, index(2), type, nlen, alen, slen, data
                let rounded = inLength > 0 ? 1 + ((inLength - 1) | 3) : 4
                let dl = inOffset + rounded
                guard dl + 8 <= offset + messageLength, raw[dl + 1] == UInt8(AF_LINK) else { continue }
                let index = UInt32(raw.loadUnaligned(fromByteOffset: dl + 2, as: UInt16.self))
                let nameLength = Int(raw[dl + 5])
                let addressLength = Int(raw[dl + 6])
                guard addressLength == 6, wantedIndex == 0 || index == wantedIndex,
                      dl + 8 + nameLength + 6 <= offset + messageLength else { continue }
                let mac = (0..<6).map { String(format: "%02x", raw[dl + 8 + nameLength + $0]) }.joined(separator: ":")
                guard mac != "ff:ff:ff:ff:ff:ff", mac != "00:00:00:00:00:00" else { continue }
                table[ip] = mac
            }
        }
        return table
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
