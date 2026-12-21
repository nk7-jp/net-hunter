# Net Hunter

Mac で使うネットワークの道具をまとめた、自分用のアプリ。Wi-Fi アナライザーに、ping・dig・LAN の機器一覧などを足していく。

- 対応: macOS 14.2 以降
- 言語: Swift / SwiftUI

## ビルド方法

Xcode のプロジェクトファイルは [XcodeGen](https://github.com/yonaskolb/XcodeGen) で `project.yml` から作る。

```sh
brew install xcodegen
git clone https://github.com/nk7-jp/net-hunter.git
cd net-hunter
xcodegen generate
open NetHunter.xcodeproj
```

Xcode で ⌘R を押すと起動する。署名は「Sign to Run Locally」なので、Apple Developer Program は不要。

コマンドでビルドするなら `scripts/build.sh`。リポジトリ直下に `.signing-team`（Apple Development 証明書のチーム ID を1行）を置くと、その証明書で署名する。ad hoc 署名だとビルドし直すたびに位置情報の許可が外れるので、無料の Apple アカウントでも証明書を作っておくとよい（Xcode › Settings › Accounts › Manage Certificates）。`.signing-team` は git に入らない。

初回の起動時に位置情報の許可を求められる。macOS では、位置情報を許可しないと Wi-Fi のネットワーク名（SSID）と BSSID が読めない。あとから変える場合は、システム設定 › プライバシーとセキュリティ › 位置情報サービス で設定する。

## ツール

| ツール | 内容 |
| --- | --- |
| 診断 | 「診断する」ボタン1つで、接続情報・ルーターとインターネットへの ping・Wi-Fi の周り・通信の制限・経路・DNS の速さ・速度（・LAN の機器）を順に調べ、気になる点を一覧にする。カードを押すと各ツールの詳細へ |
| Wi-Fi | 接続中の RSSI・ノイズ・SNR・チャンネル・帯域幅・規格・リンク速度。RSSI とノイズ、リンク速度の変化のグラフ（直近10分）。周りの Wi-Fi の一覧と、帯域ごとのチャンネルの混み具合の図（自動スキャンは初期オフ、オンで30秒ごと） |
| 速度テスト | Cloudflare（speed.cloudflare.com）の計測用アドレスで、応答時間・ジッター・下り・上り・負荷をかけている間の遅延を測る。Apple の networkQuality も選べる。結果は測ったときの Wi-Fi（SSID・帯域・チャンネル・強さ）と一緒に履歴に残る。計測中は Wi-Fi の自動スキャンを止める |
| VPN・接続の状態 | Cloudflare の /cdn-cgi/trace を IPv4・IPv6・名前での接続ごとに読み、WARP・Zero Trust Gateway が効いているか、出口の IP と拠点、HTTP・TLS・鍵交換（耐量子か）・ECH を表示。この Mac の VPN 設定（`scutil --nc list`）、utun などのトンネル、WARP アプリがあれば warp-cli の状態（トンネル方式など）も出す |
| 通信チェック | 外へどの通信が出られるかの一覧。TCP（443・80・22・3389・5900・1194・1723・25・587・993・8080・25565）は portquiz.net への接続、UDP は STUN（通話）・DNS・NTP への問い合わせ、HTTP/3 は Cloudflare に QUIC で接続できたかで判断。DoT・DoH も確かめる |
| 自分の IP・DNS 設定 | この Mac の IPv4/IPv6・MAC・MTU、ルーターと DHCP、使っている DNS（自動か手動か）、プロキシ、外から見た IPv4/IPv6 とネットワーク（AS）。全部コピーできる |
| traceroute（経路） | 相手までのルーターを ICMP か UDP でたどり、各段の応答時間・名前・ネットワーク（AS）・国を表示。通るネットワークの並びと、時間が大きく増える所・止まる所をまとめる |
| DNS 速度比べ | 今の DNS と Cloudflare・Google・Quad9・AdGuard・OpenDNS（UDP 53）、DoH（Cloudflare・Google・Quad9・AdGuard・IIJ）に同じ 10 件を問い合わせて比べる |
| ポート確認 | 相手のどのポートが開いているか（よく使うポート、範囲指定可）。開いていればあいさつ（バナー）も表示 |
| whois | ドメイン・IP・AS 番号の持ち主や期限。RDAP（HTTPS）を先に使い、だめなら whois コマンド（.jp は JPRS） |
| HTTP ヘッダー・証明書 | 転送の流れ、ステータス・ヘッダー、HTTP/2・3、TLS の版と暗号、時間の内訳、安全のためのヘッダーの有無、証明書の連なりと期限 |
| Bluetooth | 登録済みの機器（接続中か、電池残量）と、周りの BLE 機器（名前・種類・メーカー・電波の強さ） |
