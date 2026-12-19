import SwiftUI

enum Tool: String, CaseIterable, Identifiable {
    case wifi, ping, dig, lan

    var id: String { rawValue }

    var title: String {
        switch self {
        case .wifi: "Wi-Fi"
        case .ping: "Ping"
        case .dig: "DNS（dig）"
        case .lan: "LAN の機器"
        }
    }

    var symbol: String {
        switch self {
        case .wifi: "wifi"
        case .ping: "waveform.path.ecg"
        case .dig: "magnifyingglass"
        case .lan: "network"
        }
    }
}

struct ContentView: View {
    @SceneStorage("tool") private var selection: Tool = .wifi

    var body: some View {
        NavigationSplitView {
            List(Tool.allCases, selection: Binding(get: { selection }, set: { if let v = $0 { selection = v } })) { tool in
                Label(tool.title, systemImage: tool.symbol).tag(tool)
            }
            .navigationSplitViewColumnWidth(min: 160, ideal: 180)
        } detail: {
            switch selection {
            case .wifi: WiFiView()
            case .ping: PingView()
            case .dig: DigView()
            case .lan: LANView()
            }
        }
    }
}
