import Foundation

/// What the check results mean for everyday use.
struct ReachVerdict: Identifiable {
    enum Level: Int { case blocked = 0, limited = 1, ok = 2 }
    let id: String          // the activity
    let level: Level
    let reason: String
    var workaround: String?
}

extension ReachCheckModel {
    private func outcome(_ id: String) -> ReachOutcome { items.first { $0.id == id }?.outcome ?? .pending }
    private func passes(_ id: String) -> Bool { outcome(id) == .ok }
    private func fails(_ id: String) -> Bool { outcome(id) == .blocked }

    var hasResults: Bool { lastRun != nil }

    var udpBlocked: Bool { ["stun-g", "stun-cf", "h3", "dns", "ntp"].filter { fails($0) }.count >= 4 }
    private var tcpResetCount: Int {
        items.filter { $0.outcome == .blocked && ($0.note?.contains("切断") ?? false) }.count
    }

    /// One line on the network as a whole.
    var headline: String {
        let blocked = verdicts.filter { $0.level == .blocked }.count
        let limited = verdicts.filter { $0.level == .limited }.count
        if blocked == 0 && limited == 0 { return "目立った制限はありません。" }
        var parts: [String] = []
        if udpBlocked { parts.append("UDP がほぼ全部止められています") }
        if tcpResetCount >= 3 { parts.append("Web とメール以外のポートは、つながった直後に切られます") }
        if parts.isEmpty { parts.append("一部の通信が止められています") }
        return parts.joined(separator: "。") + "。制限の強いネットワークです。"
    }

    var verdicts: [ReachVerdict] {
        guard hasResults else { return [] }
        var list: [ReachVerdict] = []

        list.append(passes("web")
            ? ReachVerdict(id: "Web・動画サイト", level: .ok, reason: "HTTPS が通ります")
            : ReachVerdict(id: "Web・動画サイト", level: .blocked, reason: "HTTPS（443）も通りません"))

        if passes("stun-g") || passes("stun-cf") {
            list.append(ReachVerdict(id: "LINE・Discord・Meet などの通話", level: .ok, reason: "STUN（UDP）が通ります"))
        } else {
            list.append(ReachVerdict(id: "LINE・Discord・Meet などの通話", level: .limited,
                                     reason: "通話に使う UDP（STUN）が止められています。TCP の中継に頼るので、つながらない・途切れる・遅れることがあります",
                                     workaround: "スマホのテザリングに切り替えると直ることが多いです"))
        }

        if fails("h3") {
            list.append(ReachVerdict(id: "HTTP/3（QUIC）", level: .limited, reason: "使えず HTTP/2 に落ちます。Web 自体は問題ありません"))
        }

        if fails("rdp") {
            list.append(ReachVerdict(id: "リモートデスクトップ", level: .blocked, reason: "3389 番がつながった直後に切られます",
                                     workaround: passes("tv") ? "TeamViewer（5938）や Chrome リモート デスクトップのように中継するものは使えます"
                                                              : "Chrome リモート デスクトップなど、443 番で中継するものなら使える可能性があります"))
        }
        if fails("ssh") {
            list.append(ReachVerdict(id: "SSH・git（ssh）", level: .blocked, reason: "22 番が使えません",
                                     workaround: "GitHub は HTTPS で clone するか、ssh.github.com の 443 番を使います"))
        }
        if fails("vnc") {
            list.append(ReachVerdict(id: "画面共有（VNC）", level: .blocked, reason: "5900 番が使えません"))
        }

        // VPN
        var vpnNotes: [String] = []
        if fails("ovpn") { vpnNotes.append("OpenVPN（1194）") }
        if fails("pptp") { vpnNotes.append("PPTP") }
        if udpBlocked { vpnNotes.append("WireGuard・IPsec など UDP のもの") }
        if !vpnNotes.isEmpty {
            let warp = passes("h3") ? "WARP は MASQUE（HTTP/3）なら使えます"
                : "WARP は WireGuard・HTTP/3 では無理で、HTTP/2 にフォールバックできればつながります"
            list.append(ReachVerdict(id: "VPN", level: .limited, reason: vpnNotes.joined(separator: "・") + " は使えません",
                                     workaround: warp + "。443 番の TCP で動く VPN は通る可能性があります"))
        }

        if fails("dns") {
            list.append(ReachVerdict(id: "外の DNS（1.1.1.1 など）", level: passes("doh") || passes("dot") ? .limited : .blocked,
                                     reason: "53 番で直接は問い合わせできません",
                                     workaround: passes("doh") && passes("dot") ? "DNS over HTTPS / TLS なら使えます"
                                        : passes("doh") ? "DNS over HTTPS なら使えます（DNS over TLS は止められています）"
                                        : passes("dot") ? "DNS over TLS なら使えます" : nil))
        }
        if fails("ntp") {
            list.append(ReachVerdict(id: "時刻合わせ（NTP）", level: .limited, reason: "外の時刻サーバーに届きません",
                                     workaround: "Mac の時計が少しずれることがあります"))
        }
        if fails("smtp") {
            list.append(ReachVerdict(id: "メール", level: passes("sub") && passes("imaps") ? .ok : .limited,
                                     reason: passes("sub") && passes("imaps") ? "送信（587）と受信（993）は通ります。25 番は止め（よくある設定）"
                                                                            : "メールのポートの一部が止められています"))
        }
        if fails("game") || udpBlocked {
            list.append(ReachVerdict(id: "オンラインゲーム", level: .limited,
                                     reason: udpBlocked ? "多くのゲームが使う UDP が止められています" : "Minecraft（25565）などのポートが使えません"))
        }
        return list.sorted { $0.level.rawValue < $1.level.rawValue }
    }
}
