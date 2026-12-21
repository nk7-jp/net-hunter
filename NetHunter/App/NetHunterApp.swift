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
        }
        .defaultSize(width: 1180, height: 760)
    }
}
