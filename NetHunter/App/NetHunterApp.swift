import SwiftUI

@main
struct NetHunterApp: App {
    @State private var wifi = WiFiModel()
    @State private var ping = PingModel()
    @State private var dig = DigModel()
    @State private var lan = LANScanner()
    @State private var speed = SpeedTestModel()

    var body: some Scene {
        WindowGroup("Net Hunter") {
            ContentView()
                .environment(wifi)
                .environment(ping)
                .environment(dig)
                .environment(lan)
                .environment(speed)
        }
        .defaultSize(width: 1180, height: 760)
    }
}
