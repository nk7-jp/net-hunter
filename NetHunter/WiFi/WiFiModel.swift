import AppKit
import CoreLocation
import CoreWLAN
import Foundation

enum WiFiBand: String, CaseIterable, Identifiable {
    case ghz24 = "2.4 GHz", ghz5 = "5 GHz", ghz6 = "6 GHz", unknown = "?"
    var id: String { rawValue }

    init(_ band: CWChannelBand?) {
        switch band {
        case .band2GHz: self = .ghz24
        case .band5GHz: self = .ghz5
        case .band6GHz: self = .ghz6
        default: self = .unknown
        }
    }
}

func channelWidthMHz(_ width: CWChannelWidth?) -> Int {
    switch width {
    case .width20MHz: 20
    case .width40MHz: 40
    case .width80MHz: 80
    case .width160MHz: 160
    default: 20
    }
}

func phyName(_ mode: CWPHYMode) -> String {
    switch mode {
    case .mode11a: "802.11a"
    case .mode11b: "802.11b"
    case .mode11g: "802.11g"
    case .mode11n: "802.11n（Wi-Fi 4）"
    case .mode11ac: "802.11ac（Wi-Fi 5）"
    case .mode11ax: "802.11ax（Wi-Fi 6/6E）"
    case .modeNone: "-"
    default: "802.11be（Wi-Fi 7）など"
    }
}

func securityName(_ security: CWSecurity) -> String {
    switch security {
    case .none: "なし"
    case .WEP, .dynamicWEP: "WEP"
    case .wpaPersonal, .wpaPersonalMixed: "WPA"
    case .wpa2Personal, .personal: "WPA2"
    case .wpa3Personal: "WPA3"
    case .wpa3Transition: "WPA2/WPA3"
    case .wpaEnterprise, .wpaEnterpriseMixed, .wpa2Enterprise, .enterprise: "WPA2 エンタープライズ"
    case .wpa3Enterprise: "WPA3 エンタープライズ"
    case .unknown: "?"
    default: "その他"
    }
}

func networkSecurity(_ network: CWNetwork) -> String {
    if network.supportsSecurity(.wpa3Personal) && network.supportsSecurity(.wpa2Personal) { return "WPA2/WPA3" }
    if network.supportsSecurity(.wpa3Personal) { return "WPA3" }
    if network.supportsSecurity(.wpa3Transition) { return "WPA2/WPA3" }
    if network.supportsSecurity(.wpa3Enterprise) { return "WPA3 エンタープライズ" }
    if network.supportsSecurity(.wpa2Enterprise) || network.supportsSecurity(.enterprise) { return "WPA2 エンタープライズ" }
    if network.supportsSecurity(.wpa2Personal) { return "WPA2" }
    if network.supportsSecurity(.wpaPersonal) { return "WPA" }
    if network.supportsSecurity(.WEP) { return "WEP" }
    if network.supportsSecurity(.none) { return "なし" }
    return "?"
}

/// The channel number at the middle of the whole (bonded) channel.
func channelCenter(primary: Int, widthMHz: Int, band: WiFiBand) -> Double {
    let p = Double(primary)
    switch band {
    case .ghz24:
        // 2.4 GHz 40 MHz: the secondary channel is usually above for 1–7 and below for 8–13.
        if widthMHz >= 40 { return primary <= 7 ? p + 2 : p - 2 }
        return p
    case .ghz5, .ghz6:
        guard widthMHz > 20 else { return p }
        // Bonded channels are aligned blocks: 5 GHz from 36, 100 and 149; 6 GHz from 1.
        let start: Int
        if band == .ghz6 { start = 1 } else if primary >= 149 { start = 149 } else if primary >= 100 { start = 100 } else { start = 36 }
        let block = widthMHz / 5   // 40 MHz → 8 channel numbers
        let base = start + max(0, primary - start) / block * block
        return Double(base) + Double(block) / 2 - 2
    case .unknown:
        return p
    }
}

struct CurrentWiFi {
    var interfaceName = "-"
    var powerOn = false
    var ssid: String?
    var bssid: String?
    var rssi = 0
    var noise = 0
    var channel = 0
    var widthMHz = 20
    var band: WiFiBand = .unknown
    var phy = "-"
    var txRate = 0.0
    var txPower = 0
    var security = "-"
    var countryCode: String?
    var macAddress: String?

    var snr: Int { rssi - noise }
    var connected: Bool { rssi != 0 }
}

struct WiFiSample: Identifiable {
    let id = UUID()
    let time: Date
    let rssi: Int
    let noise: Int
    let txRate: Double
}

struct NearbyNetwork: Identifiable, Hashable {
    let id: String
    let ssid: String?
    let bssid: String?
    let rssi: Int
    let noise: Int
    let channel: Int
    let widthMHz: Int
    let band: WiFiBand
    let security: String
    var isCurrent: Bool
    var vendor: String?
    /// For a hidden network: which visible network the same access point seems to send.
    var sameDeviceAs: String?
    /// macOS gave no names at all in this scan (no location permission, or the app is in the background).
    var namesWithheld = false

    var center: Double { channelCenter(primary: channel, widthMHz: widthMHz, band: band) }
    var isHidden: Bool { !namesWithheld && (ssid == nil || ssid?.isEmpty == true) }
    var displayName: String { namesWithheld ? "（名前不明）" : isHidden ? "（非公開）" : ssid! }
}

@Observable
@MainActor
final class WiFiModel: NSObject, CLLocationManagerDelegate {
    var current = CurrentWiFi()
    var history: [WiFiSample] = []
    var networks: [NearbyNetwork] = []
    var scanning = false
    var lastScan: Date?
    var scanError: String?
    /// Repeat the scan every `autoScanInterval` seconds. Off by default; the choice is remembered.
    var autoScan = UserDefaults.standard.bool(forKey: "wifiAutoScan") {
        didSet { UserDefaults.standard.set(autoScan, forKey: "wifiAutoScan") }
    }
    let autoScanInterval = 30
    /// Set during a speed test: scanning briefly takes the radio off the network and slows transfers.
    var scansPaused = false
    var locationAllowed = false
    var locationDenied = false

    private let client = CWWiFiClient.shared()
    private let locationManager = CLLocationManager()
    private var timer: Timer?
    private var tick = 0
    private let historyLimit = 600

    override init() {
        super.init()
        locationManager.delegate = self
        updateAuthorization(locationManager.authorizationStatus)
        if locationManager.authorizationStatus == .notDetermined {
            locationManager.requestWhenInUseAuthorization()
        }
        refreshCurrent()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.onTick() }
        }
        Task { await scan() }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.scansPaused else { return }
                Task { await self.scan() }
            }
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.updateAuthorization(status)
            self.refreshCurrent()
            await self.scan()
        }
    }

    private func updateAuthorization(_ status: CLAuthorizationStatus) {
        locationDenied = status == .denied || status == .restricted
        locationAllowed = status != .notDetermined && !locationDenied
    }

    func requestLocation() {
        locationManager.requestWhenInUseAuthorization()
    }

    private func onTick() {
        refreshCurrent()
        tick += 1
        if autoScan && !scansPaused && tick % autoScanInterval == 0 && !scanning {
            Task { await scan() }
        }
    }

    func refreshCurrent() {
        guard let iface = client.interface() else { return }
        var c = CurrentWiFi()
        c.interfaceName = iface.interfaceName ?? "-"
        c.powerOn = iface.powerOn()
        c.ssid = iface.ssid()
        c.bssid = iface.bssid()
        c.rssi = iface.rssiValue()
        c.noise = iface.noiseMeasurement()
        if let ch = iface.wlanChannel() {
            c.channel = ch.channelNumber
            c.widthMHz = channelWidthMHz(ch.channelWidth)
            c.band = WiFiBand(ch.channelBand)
        }
        c.phy = phyName(iface.activePHYMode())
        c.txRate = iface.transmitRate()
        c.txPower = iface.transmitPower()
        c.security = securityName(iface.security())
        c.countryCode = iface.countryCode()
        c.macAddress = iface.hardwareAddress()
        current = c

        if c.connected {
            history.append(WiFiSample(time: Date(), rssi: c.rssi, noise: c.noise, txRate: c.txRate))
            if history.count > historyLimit { history.removeFirst(history.count - historyLimit) }
        }
        markCurrent()
    }

    func scan() async {
        guard !scanning, let iface = client.interface() else { return }
        scanning = true
        defer { scanning = false }
        let result: Result<[NearbyNetwork], Error> = await Task.detached(priority: .userInitiated) {
            do {
                let found = try iface.scanForNetworks(withName: nil)
                return .success(found.map { n in
                    let band = WiFiBand(n.wlanChannel?.channelBand)
                    return NearbyNetwork(
                        id: n.bssid ?? "\(n.ssid ?? "?")-\(n.wlanChannel?.channelNumber ?? 0)-\(n.rssiValue)",
                        ssid: n.ssid,
                        bssid: n.bssid,
                        rssi: n.rssiValue,
                        noise: n.noiseMeasurement,
                        channel: n.wlanChannel?.channelNumber ?? 0,
                        widthMHz: channelWidthMHz(n.wlanChannel?.channelWidth),
                        band: band,
                        security: networkSecurity(n),
                        isCurrent: false)
                })
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success(let list):
            // macOS leaves out every SSID and BSSID while the app has not been in front yet.
            var list = list
            if !list.isEmpty && list.allSatisfy({ $0.ssid == nil && $0.bssid == nil }) {
                scanError = locationAllowed
                    ? "ネットワーク名を取得できませんでした（アプリが裏にあると起きます）。ウインドウをクリックすると取り直します。"
                    : "位置情報が許可されていないので、ネットワーク名が出ません。"
                if networks.contains(where: { !$0.isHidden && !$0.namesWithheld }) { return }   // keep the last named results
                for i in list.indices { list[i].namesWithheld = true }
            }
            await VendorDatabase.shared.loadIfNeeded()
            networks = Self.annotate(list).sorted { $0.rssi > $1.rssi }
            if list.contains(where: { $0.ssid != nil || $0.bssid != nil }) { scanError = nil }
            lastScan = Date()
            markCurrent()
        case .failure(let error):
            scanError = error.localizedDescription
        }
    }

    /// Adds maker names and, for hidden networks, the visible network whose BSSID sits next to theirs.
    /// Access points that send several SSIDs usually number their BSSIDs from one base address.
    private static func annotate(_ list: [NearbyNetwork]) -> [NearbyNetwork] {
        func value(_ mac: String?) -> UInt64? {
            guard let mac else { return nil }
            let parts = mac.split(separator: ":").compactMap { UInt64($0, radix: 16) }
            guard parts.count == 6 else { return nil }
            // Ignore the "locally administered" bit, which some APs set on their extra BSSIDs.
            return parts.reduce(0) { $0 << 8 | $1 } & ~(UInt64(0x02) << 40)
        }
        let vendors = VendorDatabase.shared
        var result = list
        for i in result.indices {
            if let b = result[i].bssid {
                result[i].vendor = vendors.lookup(b)
                if result[i].vendor == nil && VendorDatabase.isLocallyAdministered(b) {
                    // Try the same address with the bit cleared (the AP's real maker prefix).
                    var parts = b.split(separator: ":").map(String.init)
                    if let first = UInt8(parts[0], radix: 16) {
                        parts[0] = String(format: "%02x", first & ~0x02)
                        result[i].vendor = vendors.lookup(parts.joined(separator: ":"))
                    }
                }
            }
            guard result[i].ssid == nil || result[i].ssid?.isEmpty == true, let v = value(result[i].bssid) else { continue }
            let near = list
                .filter { $0.ssid?.isEmpty == false }
                .compactMap { n -> (NearbyNetwork, UInt64)? in
                    guard let w = value(n.bssid) else { return nil }
                    let d = v > w ? v - w : w - v
                    return d <= 0x20 ? (n, d) : nil
                }
                .min { $0.1 < $1.1 }
            result[i].sameDeviceAs = near?.0.ssid
        }
        return result
    }

    private func markCurrent() {
        let c = current
        var currentID: String?
        if let b = c.bssid, networks.contains(where: { $0.bssid == b }) {
            currentID = networks.first { $0.bssid == b }?.id
        } else if c.connected {
            // Without BSSIDs: same channel and band (and SSID when known), closest in strength.
            currentID = networks
                .filter { $0.channel == c.channel && $0.band == c.band && (c.ssid == nil || $0.ssid == nil || c.ssid == $0.ssid) }
                .min { abs($0.rssi - c.rssi) < abs($1.rssi - c.rssi) }?.id
        }
        for i in networks.indices {
            let match = networks[i].id == currentID
            if networks[i].isCurrent != match { networks[i].isCurrent = match }
        }
    }
}
