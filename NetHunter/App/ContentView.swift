import SwiftUI

enum Tool: String, CaseIterable, Identifiable {
    case dashboard
    case wifi, lan
    case speed, reach, vpn, ipinfo
    case ping, trace, dig, dnsBench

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
        }
    }

    /// Sidebar groups, so the list stays short to scan as tools are added.
    static let sections: [(title: String, tools: [Tool])] = [
        ("", [.dashboard]),
        ("Wi-Fi・LAN", [.wifi, .lan]),
        ("回線", [.speed, .reach, .vpn, .ipinfo]),
        ("ツール", [.ping, .trace, .dig, .dnsBench]),
    ]
}

extension EnvironmentValues {
    /// Switches the sidebar to another tool (used by the dashboard's cards).
    @Entry var openTool: (Tool) -> Void = { _ in }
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
                }
            }
            .environment(\.openTool) { selection = $0 }
        }
    }

    private func row(_ tool: Tool) -> some View {
        Label(tool.title, systemImage: tool.symbol).tag(tool)
    }
}
