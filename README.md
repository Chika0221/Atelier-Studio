# Atelier Studio

モジュール拡張型自作キーボード **Atelier Board** のコンパニオンアプリです。Windows / Linux でキーマップ、モジュールの割り当て、アプリ別音量、コマンド実行、OLED 表示をまとめて設定することを目指しています。

設計は **Flutter の設定GUI + Rust の常駐デーモン** の2プロセス構成です。両方をこのリポジトリで管理しています。現在は「Vial ファームのキーボードを見つけ、キーマップを読み、キーを1個ずつ書く」までが動く段階です。

## 現在の状態

2026-12-25 時点のソースに基づく状態です。「設計済み」は利用可能な機能を意味しません。

| 項目 | 状態 |
| --- | --- |
| Rust デーモン | `daemon/` の Cargo workspace（4 crate）。Vial キーボードの検出（VID/PID 非依存、約2秒ごとの再列挙）、VIA / Vial コマンドでの読み書きを実装 |
| IPC | 127.0.0.1 の TCP + JSON Lines、トークン認証を実装。`hello`・診断・キーボード情報・キーマップの取得 / 1キー書き込みと、その変更イベントまで（[IPC 仕様](protocol/ipc.md) §4・§5） |
| GUI | M3E（`material_ui`）のシェル、カスタムタイトルバー、サイドバー（「キーマップ」「マクロ」「音量」「診断」「監査ログ」）。デーモンへの接続状態・キーボードの有無を案内 |
| キーマップ | 全レイヤーの読み出しと配列図の表示、1キー書き込み（書く前後に読んで照合）まで実装。下書き → ［適用］でまとめて書く（`Ctrl+S`）、適用済みの変更履歴（`history.json`・直近 50 件）と Undo / Redo・履歴パネルまで実装。レイヤーのコピー・入れ替え（下書きに載り、Undo 1 回で戻る）と、CLI と同じ YAML での書き出し・読み込みも画面からできる。既定キーマップへのリセットは未実装 |
| 診断 | HID / udev / 音声（Linux は `pactl`、Windows は Core Audio）の確認と表示を実装。**Windows は動作未確認** |
| AI 連携 | CLI `atelier`（状態・キーマップの書き出し / 差分 / 適用・Undo / Redo・履歴・監視・監査ログ・マクロの一覧 / 書き出し / 差分 / 保存 / 削除 / テスト実行・診断・配列図・キーコード一覧・Vialモードの切り替え）と、デーモン側のガードレール・承認キュー・監査ログ、GUI の承認ダイアログ・変更バナー・監査ログ画面を実装。エージェント（非対話）からの書き込みは GUI とデスクトップ通知で承認する。時間が来ると自動で戻る試し打ち（`--trial`）も実装。CLI のユーザー定義アクション操作・組み込み端末は未実装 |
| Vialモード | 手動の切り替えのみ。GUI のメニュー「ファイル」・トレイ・`atelier vial-mode on` から入り、帯の［解除］・トレイ・`atelier vial-mode off` で抜ける（CLI の切り替えは承認不要で、監査ログに残る）。この間デーモンはキーボードを閉じ、キーマップは最後に読んだ内容の読み取り専用（自動検知は未実装） |
| トレイ | デーモンが出す（Linux は StatusNotifierItem、Windows は通知領域。**Windows は動作未確認**）。状態の表示、ウィンドウを開く（デーモンと同じフォルダの GUI を起動）、Vialモードの切り替え、直前の変更を戻す、承認待ちの件数、試し打ちの維持・取り消し。レイヤー表示は未実装 |
| 挿抜のポップアップ | キーボードを挿した・抜いた・起動時に繋がっていたときに、画面下中央に数秒出す（`atelier-popup`。接続はキーボードの配列図と名前を弾むように出して黄色い光が1回広がり、取り外しはアイコンと1行。Linux の Wayland で layer-shell が要る。出せない環境と Windows はデスクトップ通知）。モジュールの分は未実装 |
| GUI からのデーモン起動 | デーモンが動いていなければ GUI が起動する（環境変数 `ATELIER_DAEMON_PATH`、無ければ GUI と同じフォルダの `atelier-daemon`）。自動で起動するのは GUI の1回の実行につき1回で、［再試行］でも起動する。GUI を閉じてもデーモンは残る。二重起動はデーモンが防ぐ（`daemon.lock`。2つ目はすぐ終了） |
| マクロ | PC 側のマクロ（キー送信・テキスト入力・アプリ起動・コマンド実行・変換して貼り付け・待機・通知・ユーザー定義アクション）の保存・編集・承認（plan → 承認 → apply）・テスト実行を実装。Linux（Wayland）は `/dev/uinput`・`wl-copy` / `wl-paste`・`notify-send`、Windows は `SendInput`・PowerShell などを使用（**Windows は動作未確認**。手順は [Windows での動作確認](docs/windows-check.md)）。キーボードからの起動とモジュール操作子への割り当ては未実装 |
| アプリ別音量 | 再生中のアプリの一覧と、アプリごとの音量（0〜100%）・ミュートを GUI の「音量」画面で操作。Linux は `pactl`、Windows は Core Audio（**動作未確認**）。変更できるのは GUI だけ。フェーダー・プロファイルとの接続は未実装 |
| モジュール設定・プロファイル・OLED・自動起動 | 未実装 |
| 配布 | 同梱ビルドスクリプト、udev ルール、systemd user unit、deb 定義あり。deb の Maintainer などは未確定 |
| テスト | Rust（`daemon/` の単体・結合テスト、偽デバイス使用）と Flutter（`test/`）の自動テストあり |

キーマップ画面を使うにはデーモンの起動と Vial ファームのキーボードが必要です（開発時は[仮想キーボード](#実機なしで開発する仮想キーボード)でも動かせます）。Linux での手順は [Linux での準備と実機確認](docs/linux-setup.md) にあります。Windows での動作と Atelier Board 本体での動作は未確認です。

### CLI（`atelier`）

デーモンが動いている状態で、`cd daemon && cargo run -p atelier-cli -- <コマンド>`（または `cargo build -p atelier-cli` で作った `atelier`）を使います。`--json` で機械可読な出力、`--help` で例つきの説明が出ます。

```sh
atelier status                       # デーモン・キーボードの状態
atelier keymap export > km.yaml      # 全レイヤーを YAML で書き出す（revision 付き）
atelier keymap show --layer 0        # 配列図の形で見る
atelier keymap diff km.yaml          # 実機との差分だけ見る（書かない）
atelier keymap apply km.yaml         # 差分を確認して適用（端末なら y/N、--yes で省略）
atelier keymap apply km.yaml --trial # 60 秒だけ試す（［維持］しなければ自動で戻る。秒数は 5〜600）
atelier undo / redo / history        # 履歴を辿る
atelier watch                        # 変更イベントを流す（キー入力の内容は出さない）
atelier log                          # 監査ログ
atelier diag                         # 繋がらないときの原因と対処
atelier layout / keycodes            # キーの座標・使えるキーコードの一覧
atelier vial-mode on / off           # Vialモードの切り替え
atelier audio sessions               # 再生中のアプリの一覧
atelier macro list / show hello      # マクロの一覧・中身と承認の状態
atelier macro export hello -o m.yaml # YAML で書き出す（revision 付き）
atelier macro diff m.yaml            # 差分だけ見る（書かない）
atelier macro apply m.yaml           # 新規作成・更新（GUI の承認を待つ）
atelier macro delete hello           # 削除（GUI の承認を待つ）
atelier macro test hello             # 承認済みマクロを1回実行
```

マクロは任意のコマンドを実行できるため、`macro apply` と `macro delete` は端末で人が実行しても必ず GUI の承認を待ちます（`--yes` でも飛ばせません）。`macro test` は、対話的な端末からは承認済みならそのまま実行し、非対話の呼び出しは毎回承認を待ちます。

端末につながっていない呼び出し（エージェントなど）や環境変数 `ATELIER_AGENT_SESSION=1` のときは、書き込みを GUI の承認ダイアログとデスクトップ通知で待ちます（`--yes` は無効、期限は既定 120 秒で、過ぎると却下）。終了コード: 0 成功 / 2 使い方 / 3 デーモンに繋がらない / 4 キーボードなし / 5 Vialモード / 6 却下 / 7 期限切れ / 8 ガードレール・禁止キー / 9 競合。

承認を待たずに進めたいときは `--no-wait` を付けます（例: `atelier keymap apply km.yaml --no-wait`）。承認待ちの ID だけを受け取って終わるので、後で `atelier pending status <id>` で結果を確かめます。承認は同じく GUI で行い、結果はデーモンを再起動すると消えます。

## 開発環境

- Linux または Windows の Flutter desktop 開発環境。
- Dart SDK 制約 **`^3.14.0-294.0.dev`** を満たす Flutter SDK。stable チャネルで動くとは限りません。
- ローカル UI パッケージ `detent_ui`。
- デーモン用の Rust（stable。edition 2024 のため 1.85 以上。`daemon/rust-toolchain.toml` で stable と clippy / rustfmt を指定）。Windows はトレイの依存（`tray-icon`）のため 1.92 以上。

本書作成時のローカル SDK は Flutter `3.49.0-1.0.pre-307` / Dart `3.14.0-294.0.dev`（master）です。環境の記録であり、SDK の固定や両OSでの動作保証ではありません。

`detent_ui` は現在、`pubspec.yaml` に次の絶対パスで指定されています。

```yaml
detent_ui:
  path: /home/chika/dev/projects/flutter-packages/detent_ui
```

別環境では `detent_ui` のソースを用意し、`path` を配置先に変更してから依存を取得してください。Windows でも変更が必要です。

## 起動

GUI はデーモンを自動では起動しないので、先にデーモンを起動します（Linux では初回に udev ルールの導入が必要です。[Linux での準備と実機確認](docs/linux-setup.md) §1）。

```sh
cd daemon
cargo run -p atelier-daemon
# 細かいログ: RUST_LOG=debug cargo run -p atelier-daemon
```

Linux で挿抜のポップアップを出すには、先に `daemon/` で `cargo build -p atelier-popup` を実行します（GTK4 と gtk4-layer-shell の開発ファイルが要ります）。デーモンは自分と同じフォルダの `atelier-popup` を起動し、無ければデスクトップ通知にします。`atelier-popup` は引数なしの `cargo build` / `cargo test` の対象外なので、確認は `-p atelier-popup` を付けます。

デーモンは接続ファイル `daemon.json` を設定ディレクトリ（Linux の既定は `~/.config/atelier/`）に書き、GUI はそれを読んで接続します。場所を変えるときは `ATELIER_CONFIG_DIR` を GUI とデーモンの両方に同じ値で付けます。

GUI はリポジトリのルートで実行します。

```sh
flutter doctor -v
flutter pub get
flutter devices
```

Linux:

```sh
flutter run -d linux
```

Windows（Windows 上で実行）:

```powershell
flutter run -d windows
```

サイドバーに「キーマップ」「診断」が表示されます。デーモンが動いていない、またはキーボードが見つからないときは、その案内が表示されます。設定の保存はまだ行いません。

### 実機なしで開発する（仮想キーボード）

`ATELIER_FAKE_KEYBOARD=1` を付けてデーモンを起動すると、実機の代わりに Atelier Board の配列（50 キー・4 レイヤー）を持つ仮想キーボードに繋ぎます。

```sh
# daemon/ で
ATELIER_CONFIG_DIR=/tmp/atelier-dev ATELIER_FAKE_KEYBOARD=1 cargo run -p atelier-daemon

# 別のターミナルで、リポジトリのルートから
ATELIER_CONFIG_DIR=/tmp/atelier-dev flutter run -d linux
```

- `ATELIER_CONFIG_DIR` を分けるのは、普段使う `daemon.json`・適用履歴などと混ざらないようにするためです。
- 実機の HID には触れません。キーマップはメモリ上だけで、デーモンを再起動すると初期状態に戻ります（履歴やマクロのファイルは設定ディレクトリに残ります）。
- USB の抜き差し・udev の権限・実ファーム固有の挙動は確認できません。
- **マクロのテスト実行は仮想ではありません。** この PC に実際にキーを送り、コマンドを実行します。
- 値は `1` で有効、未設定・空・`0` で実機です。それ以外はエラーで起動しません。

## 解析・ビルド

Linux:

```sh
flutter analyze
flutter build linux --release
```

Windows の GUI は Windows 上でビルドします。

```powershell
flutter build windows --release
```

テスト:

```sh
flutter test
cd daemon && cargo test
```

`atelier-hid` の実機用実装（hidapi）を外して偽デバイスだけでテストするときは `cargo test -p atelier-hid --no-default-features` とします。

これらは実行手順であり、本書作成時の実行成功を示すものではありません。

Linux で UI パッケージ（現在は `detent_ui`）を更新した後に依存を取り直す補助スクリプトもあります。`flutter clean` と `flutter pub get` を実行します（スクリプト名は `box_ui` 時代のままです）。

```sh
bash scripts/reload_boxui.sh
```

### デーモン同梱ビルド

`scripts/build_all.sh`（Linux / deb）と `packaging/windows/make_zip.ps1`（Windows / zip）は、デーモン（`cargo build --release`）と GUI を release ビルドして `dist/` に並べる同梱配布用です（`build_all.sh --deb` で deb も作ります）。本書作成時の実行成功は確認していません。

両スクリプトは GUI が同じディレクトリのデーモンを起動する前提（`lib/data/daemon_launcher.dart`）で並べます。deb の Maintainer は未設定、`scripts/sync_vial_json.sh` は TODO のみです（配列定義は現在デーモンがキーボードから読むため、`assets/keyboard/` は使っていません）。udev ルールは VID/PID に依存せず、Vial のシリアル番号で照合します。

## リポジトリ構成

```text
daemon/                  Rust の常駐デーモン（Cargo workspace）
  crates/atelier-core/   キーコード・キーマップ・vial.json（KLE）の解釈（I/O なし）
  crates/atelier-hid/    Raw HID の抽象化と VIA / Vial プロトコル、テスト用の偽デバイス
  crates/atelier-ipc/    IPC のメッセージ型・トークン・JSON Lines サーバ
  crates/atelier-daemon/ 起動・要求処理・キーボード接続・キーマップ読み書き・診断
  crates/atelier-popup/  画面下のポップアップ（GTK4 + layer-shell。デーモンが起動する。Linux だけ）
lib/                     Flutter GUI
  app/                   アプリ本体・シェル・テーマ
  core/ipc/              デーモンとの接続（接続ファイル・クライアント・メッセージ）
  core/keyboard/         キーコード表・配列図の計算
  data/                  接続・キーボード・キーマップのリポジトリ
  features/              画面（home の接続状態表示、keymap、settings/diagnostics）
  shared/・widgets/      タイトルバーなどの共通部品
assets/fonts/            Kosugi Maru / Black Ops One と各ライセンス
linux/・windows/         Flutter のプラットフォームランナー
protocol/                IPC 仕様とメッセージ例（fixtures）
packaging/               udev・systemd・deb・Windows zip の定義とスクリプト
scripts/                 開発・ビルド補助スクリプト
test/                    Flutter のテスト
docs/                    本リポジトリの仕様・構成設計・Linux での手順
```

実際の配置と当初計画からのずれは[構成設計](docs/directory-structure.md) §8.5 に記載されています。`assets/keyboard/` など、構成設計にあってまだ存在しないものもあります。

## 仕様・関連資料

- [Atelier Studio 仕様書](docs/specification.md): 責務、機能要件、通信、データ、受け入れ条件、未決事項。
- [ディレクトリ構成設計](docs/directory-structure.md): Flutter / Rust の予定配置と依存方向。
- [IPC メッセージ仕様](protocol/ipc.md): GUI ↔ デーモン間の通信契約の正。
- [Linux での準備と実機確認](docs/linux-setup.md): udev ルールの導入、デーモンの起動、Vial キーボードでの読み書きの確認手順。
- [Rust 学習ロードマップ](docs/rust-learning-roadmap.md): 本製品に必要な知識の学習順、練習課題、到達条件。

全体の上位仕様は Obsidian 保管庫で管理されています。

```text
/home/chika/ドキュメント/obsidian/Atelier-Core/Idea/モジュール拡張型自作キーボード 仕様書.md
```

上位仕様は分割ファイルを参照する構成です。特に「7-8 コンパニオンアプリ・ユースケース」「5-6 通信プロトコル・ファームウェア」「9-11 開発フェーズ・非機能要件・未決事項」「12 確定事項ログ」が本リポジトリに関係します。保管庫はリポジトリに同梱されていないため、本アプリに必要な要件は本リポジトリの仕様書にも記載しています。
