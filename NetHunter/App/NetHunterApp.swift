import SwiftUI

@main
struct NetHunterApp: App {
    @State private var wifi = WiFiModel()
    @State private var ping = PingModel()
    @State private var dig = DigModel()
    @State private var lan = LANScanner()
    @State private var speed = SpeedTestModel()
    @State private var vpn = VPNStatusModel()
    @State private var reach = ReachCheckModel()
    @State private var ipinfo = IPInfoModel()
    @State private var trace = TracerouteModel()
    @State private var dnsBench = DNSBenchModel()
    @State private var dashboard = DashboardModel()

    var body: some Scene {
        WindowGroup("Net Hunter") {
            ContentView()
                .environment(wifi)
                .environment(ping)
                .environment(dig)
                .environment(lan)
                .environment(speed)
                .environment(vpn)
                .environment(reach)
                .environment(ipinfo)
                .environment(trace)
                .environment(dnsBench)
                .environment(dashboard)
        }
        .defaultSize(width: 1180, height: 760)
    }
}
