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
| Wi-Fi | 接続中の RSSI・ノイズ・SNR・チャンネル・帯域幅・規格・リンク速度。RSSI とノイズ、リンク速度の変化のグラフ（直近10分）。周りの Wi-Fi の一覧と、帯域ごとのチャンネルの混み具合の図（10秒ごとに自動スキャン） |
| 速度テスト | Cloudflare（speed.cloudflare.com）の計測用アドレスで、応答時間・ジッター・下り・上り・負荷をかけている間の遅延を測る。Apple の networkQuality も選べる。結果は測ったときの Wi-Fi（SSID・帯域・チャンネル・強さ）と一緒に履歴に残る。計測中は Wi-Fi の自動スキャンを止める |
| VPN・接続の状態 | Cloudflare の /cdn-cgi/trace を IPv4・IPv6・名前での接続ごとに読み、WARP・Zero Trust Gateway が効いているか、出口の IP と拠点、HTTP・TLS・鍵交換（耐量子か）・ECH を表示。この Mac の VPN 設定（`scutil --nc list`）、utun などのトンネル、WARP アプリがあれば warp-cli の状態（トンネル方式など）も出す |
| 通信チェック | 外へどの通信が出られるかの一覧。TCP（443・80・22・3389・5900・1194・1723・25・587・993・8080・25565）は portquiz.net への接続、UDP は STUN（通話）・DNS・NTP への問い合わせ、HTTP/3 は Cloudflare に QUIC で接続できたかで判断。DoT・DoH も確かめる |
| Ping | 応答時間のグラフ、平均・最小・最大・ジッター・損失率。ルーターや 1.1.1.1 などをすぐ選べる |
| DNS（dig） | レコードの種類と DNS サーバーを選んで `dig` を実行。+short・+trace・+dnssec。結果は履歴に残る |
| LAN の機器 | 同じネットワークの全アドレスに ping を1回ずつ送り、ARP テーブルから IP・MAC を集める。名前は逆引きと mDNS、メーカー名は Wireshark の manuf 一覧（初回にダウンロードして保存） |

## これから足すもの

traceroute、DNS サーバーの速さ比べ、ポート確認、自分の IP・DNS 設定、whois、HTTP ヘッダーと証明書、Bluetooth。

## 構成

- `NetHunter/App`: アプリ本体と、左のツール一覧
- `NetHunter/Support`: コマンドの実行（`Shell`）と、経路・アドレスの取得（`NetInfo`）
- `NetHunter/WiFi`: CoreWLAN で Wi-Fi の状態とスキャン結果を取る `WiFiModel` と表示
- `NetHunter/Ping`, `NetHunter/DNS`, `NetHunter/LAN`: 各ツール
- `scripts/make_icon.py`: アイコンを作る
