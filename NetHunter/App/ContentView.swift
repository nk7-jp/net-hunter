import SwiftUI

enum Tool: String, CaseIterable, Identifiable {
    case dashboard
    case wifi, lan, bluetooth
    case speed, reach, vpn, ipinfo
    case ping, trace, dig, dnsBench, ports, whois, http

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dashboard: "診断"
        case .wifi: "Wi-Fi"
        case .lan: "LAN の機器"
        case .speed: "速度テスト"
        case .reach: "通信チェック"
        case .vpn: "VPN・接続の状態"
        case .ipinfo: "自分の IP・DNS 設定"
        case .ping: "Ping"
        case .trace: "traceroute（経路）"
        case .dig: "DNS（dig）"
        case .dnsBench: "DNS 速度比べ"
        case .bluetooth: "Bluetooth"
        case .ports: "ポート確認"
        case .whois: "whois"
        case .http: "HTTP ヘッダー・証明書"
        }
    }

    var symbol: String {
        switch self {
        case .dashboard: "stethoscope"
        case .wifi: "wifi"
        case .lan: "network"
        case .speed: "speedometer"
        case .reach: "checklist"
        case .vpn: "lock.shield"
        case .ipinfo: "globe"
        case .ping: "waveform.path.ecg"
        case .trace: "point.topleft.down.to.point.bottomright.curvepath"
        case .dig: "magnifyingglass"
        case .dnsBench: "timer"
        case .bluetooth: "dot.radiowaves.left.and.right"
        case .ports: "door.left.hand.open"
        case .whois: "person.text.rectangle"
        case .http: "lock.doc"
        }
    }

    /// Sidebar groups, so the list stays short to scan as tools are added.
    static let sections: [(title: String, tools: [Tool])] = [
        ("", [.dashboard]),
        ("Wi-Fi・LAN", [.wifi, .lan, .bluetooth]),
        ("回線", [.speed, .reach, .vpn, .ipinfo]),
        ("ツール", [.ping, .trace, .dig, .dnsBench, .ports, .whois, .http]),
    ]
}

/// Switches the sidebar to another tool (used by the dashboard's cards).
struct OpenToolAction {
    var action: (Tool) -> Void = { _ in }
    func callAsFunction(_ tool: Tool) { action(tool) }
}

extension EnvironmentValues {
    @Entry var openTool = OpenToolAction()
}

struct ContentView: View {
    @SceneStorage("tool") private var selection: Tool = .dashboard

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { selection }, set: { if let v = $0 { selection = v } })) {
                ForEach(Tool.sections, id: \.title) { section in
                    if section.title.isEmpty {
                        ForEach(section.tools) { row($0) }
                    } else {
                        Section(section.title) {
                            ForEach(section.tools) { row($0) }
                        }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 200)
        } detail: {
            Group {
                switch selection {
                case .dashboard: DashboardView()
                case .wifi: WiFiView()
                case .lan: LANView()
                case .speed: SpeedTestView()
                case .reach: ReachCheckView()
                case .vpn: VPNStatusView()
                case .ipinfo: IPInfoView()
                case .ping: PingView()
                case .trace: TracerouteView()
                case .dig: DigView()
                case .dnsBench: DNSBenchView()
                case .bluetooth: BluetoothView()
                case .ports: PortScanView()
                case .whois: WhoisView()
                case .http: HTTPInspectView()
                }
            }
            .environment(\.openTool, OpenToolAction { selection = $0 })
        }
    }

    private func row(_ tool: Tool) -> some View {
        Label(tool.title, systemImage: tool.symbol).tag(tool)
    }
}
