import Foundation
import CoreBluetooth

struct BLEDevice: Identifiable {
    let id: UUID
    var name: String?
    var rssi: Int
    var lastSeen: Date
    var companyID: UInt16?
    var manufacturerData: Data?
    var services: [String] = []
    var connectable: Bool?
    var txPower: Int?
    var count = 1

    var company: String? { companyID.map { BluetoothModel.companyName($0) ?? String(format: "0x%04X", $0) } }

    /// What the advertisement says the device is.
    var kind: String? {
        if companyID == 0x004C, let d = manufacturerData, d.count > 2 {
            switch d[2] {
            case 0x02: return "iBeacon"
            case 0x05: return "AirDrop"
            case 0x07: return "AirPods・Beats"
            case 0x09: return "AirPlay の受け側"
            case 0x0A: return "AirPlay の送り側"
            case 0x0C: return "Handoff"
            case 0x0F: return "Apple 機器（近くの操作）"
            case 0x10: return "iPhone・iPad・Mac など"
            case 0x12: return "探す（AirTag・持ち主から離れた機器）"
            default: return "Apple 機器"
            }
        }
        if services.contains("FE9F") || services.contains("FEF3") { return "Google（Fast Pair など）" }
        if services.contains("FD6F") { return "接触確認アプリ" }
        if services.contains("180D") { return "心拍計" }
        if services.contains("1812") { return "キーボード・マウス（HID）" }
        if services.contains("180F") { return "電池サービス付きの機器" }
        if services.contains("FE2C") { return "Google Fast Pair" }
        if services.contains("FD5A") { return "Samsung SmartTag" }
        return nil
    }
}

struct PairedDevice: Identifiable {
    var id: String { address ?? name }
    let name: String
    var address: String?
    var connected: Bool
    var type: String?
    var battery: [(String, String)] = []
    var firmware: String?
    var vendorID: String?
    var productID: String?
    var rssi: String?
}

struct ControllerInfo {
    var address: String?
    var chipset: String?
    var firmware: String?
    var state: String?
    var transport: String?
}

@Observable
@MainActor
final class BluetoothModel: NSObject, CBCentralManagerDelegate {
    var devices: [UUID: BLEDevice] = [:]
    var scanning = false
    var state: CBManagerState = .unknown
    var paired: [PairedDevice] = []
    var controller = ControllerInfo()
    var loadingPaired = false
    private var central: CBCentralManager?
    private var stopTask: Task<Void, Never>?

    var sortedDevices: [BLEDevice] {
        devices.values.sorted { a, b in
            if (a.name != nil) != (b.name != nil) { return a.name != nil }
            return a.rssi > b.rssi
        }
    }

    var stateText: String? {
        switch state {
        case .poweredOff: "Bluetooth がオフです"
        case .unauthorized: "Bluetooth の使用が許可されていません（システム設定 → プライバシーとセキュリティ → Bluetooth）"
        case .unsupported: "この Mac では BLE が使えません"
        default: nil
        }
    }

    func startScan(seconds: Int = 30) {
        if central == nil {
            central = CBCentralManager(delegate: self, queue: nil)   // delegate calls arrive on the main queue
        }
        scanning = true
        if central?.state == .poweredOn { beginScan() }
        stopTask?.cancel()
        stopTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.stopScan()
        }
    }

    func stopScan() {
        central?.stopScan()
        scanning = false
        stopTask?.cancel()
    }

    private func beginScan() {
        central?.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let s = central.state
        MainActor.assumeIsolated {
            state = s
            if s == .poweredOn && scanning { beginScan() }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let id = peripheral.identifier
        let rssi = RSSI.intValue
        guard rssi < 0 && rssi > -110 else { return }   // 127 means "not available"
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name
        let mfr = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        let services = ((advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []).map(\.uuidString)
        let connectable = (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue
        let tx = (advertisementData[CBAdvertisementDataTxPowerLevelKey] as? NSNumber)?.intValue
        MainActor.assumeIsolated {
            var d = devices[id] ?? BLEDevice(id: id, rssi: rssi, lastSeen: Date())
            d.count += devices[id] == nil ? 0 : 1
            // smooth the signal a little; single readings jump around
            d.rssi = devices[id] == nil ? rssi : Int((Double(d.rssi) * 0.7 + Double(rssi) * 0.3).rounded())
            d.lastSeen = Date()
            if let name, !name.isEmpty { d.name = name }
            if let mfr, mfr.count >= 2 {
                d.manufacturerData = mfr
                d.companyID = UInt16(mfr[0]) | UInt16(mfr[1]) << 8
            }
            if !services.isEmpty { d.services = services }
            if let connectable { d.connectable = connectable }
            if let tx { d.txPower = tx }
            devices[id] = d
        }
    }

    func clear() { devices = [:] }

    // MARK: - Paired devices (system_profiler)

    func loadPaired() async {
        guard !loadingPaired else { return }
        loadingPaired = true
        defer { loadingPaired = false }
        let r = await Shell.run("/usr/sbin/system_profiler", ["SPBluetoothDataType", "-json"])
        guard let json = try? JSONSerialization.jsonObject(with: Data(r.output.utf8)) as? [String: Any],
              let top = (json["SPBluetoothDataType"] as? [[String: Any]])?.first else { return }
        if let c = top["controller_properties"] as? [String: Any] {
            controller = ControllerInfo(address: c["controller_address"] as? String,
                                        chipset: c["controller_chipset"] as? String,
                                        firmware: c["controller_firmwareVersion"] as? String,
                                        state: (c["controller_state"] as? String).map { $0.contains("on") ? "オン" : "オフ" },
                                        transport: c["controller_transport"] as? String)
        }
        var list: [PairedDevice] = []
        for (key, connected) in [("device_connected", true), ("device_not_connected", false)] {
            for entry in (top[key] as? [[String: Any]]) ?? [] {
                for (name, value) in entry {
                    guard let d = value as? [String: Any] else { continue }
                    var p = PairedDevice(name: name, address: d["device_address"] as? String, connected: connected)
                    p.type = (d["device_minorType"] as? String).map(Self.minorTypeName)
                    p.firmware = d["device_firmwareVersion"] as? String
                    p.vendorID = d["device_vendorID"] as? String
                    p.productID = d["device_productID"] as? String
                    p.rssi = d["device_rssi"] as? String
                    let labels = [("device_batteryLevelMain", "本体"), ("device_batteryLevelLeft", "左"),
                                  ("device_batteryLevelRight", "右"), ("device_batteryLevelCase", "ケース")]
                    p.battery = labels.compactMap { k, l in (d[k] as? String).map { (l, $0) } }
                    list.append(p)
                }
            }
        }
        paired = list.sorted { ($0.connected ? 0 : 1, $0.name) < ($1.connected ? 0 : 1, $1.name) }
    }

    nonisolated static func minorTypeName(_ t: String) -> String {
        switch t.lowercased() {
        case "headphones", "headset": "ヘッドホン"
        case "keyboard": "キーボード"
        case "mouse": "マウス"
        case "trackpad": "トラックパッド"
        case "speaker", "loudspeaker": "スピーカー"
        case "gamepad", "joystick": "ゲームコントローラー"
        case "phone", "smartphone", "cellular": "電話"
        case "watch", "wristwatch": "時計"
        default: t
        }
    }

    nonisolated static func companyName(_ id: UInt16) -> String? {
        switch id {
        case 0x004C: "Apple"
        case 0x0006: "Microsoft"
        case 0x0075: "Samsung"
        case 0x00E0: "Google"
        case 0x012D: "Sony"
        case 0x0087: "Garmin"
        case 0x0059: "Nordic Semiconductor"
        case 0x000F: "Broadcom"
        case 0x0002: "Intel"
        case 0x001D: "Qualcomm"
        case 0x0157: "Huami（Xiaomi）"
        case 0x038F: "Xiaomi"
        case 0x027D: "Huawei"
        case 0x02E5: "Espressif"
        case 0x0171: "Amazon"
        case 0x00C4: "LG"
        case 0x009E: "Bose"
        default: nil
        }
    }
}
