# Linux での準備と実機確認の手順

> 2026-12-18 作成。Atelier Board 本体はまだ無いので、**手元の Vial ファームのキーボード（機種は問わない）**で確かめる手順。

## 1. udev ルールを入れる（初回だけ）

Linux の `/dev/hidraw*` は既定で root しか開けない。デーモンが root なしでキーボードを開けるように、udev ルールを入れる。

```sh
# リポジトリのルートで
sudo install -m 644 packaging/linux/59-atelier.rules /etc/udev/rules.d/
sudo udevadm control --reload-rules
sudo udevadm trigger --subsystem-match=hidraw
```

- ルールは **特定の VID/PID に縛らない**。Vial ファームが USB のシリアル番号に埋め込む `vial:f64c2b3c` で照合する（Vial 公式の `59-vial.rules` と同じ条件）。Atelier Board も Vial ファームなので、VID/PID が決まっても書き換え不要。
- usage page `0xFF60` で絞りたいところだが、udev は hidraw の report descriptor を `ATTRS` で照合できないので、シリアルで代用している。デーモンは開いた後に usage page `0xFF60` / usage `0x61` を確かめる。
- 既に Vial 公式の `59-vial.rules`（または旧 `99-vial.rules`）を入れているなら、それでも開ける（デーモンの診断もそれを「入っている」とみなす）。
- 入ったかの確認（キーボードを挿したまま）:

  ```sh
  ls -l /dev/hidraw*            # 対象のデバイスに "+"（ACL）が付く
  getfacl /dev/hidrawN          # user:<自分>:rw- があれば OK
  ```

  反映されないときはキーボードを挿し直す。

### 1.1. マクロのキー送信用に `/dev/uinput` を使えるようにする（マクロを使うときだけ）

マクロの `send_keys`・`paste_text`・`transform_paste`・`media` は、デーモンが `/dev/uinput` に仮想キーボード（`Atelier Macro Keyboard`）を作ってキーを送る。§1 のルールファイルに uinput の行も入っているので、§1 を済ませていれば権限は付く。あとは `uinput` モジュールを読み込む。

```sh
sudo modprobe uinput                                       # 今すぐ
echo uinput | sudo tee /etc/modules-load.d/uinput.conf     # 次の起動から自動で
sudo udevadm trigger --subsystem-match=misc --sysname-match=uinput
ls -l /dev/uinput && getfacl /dev/uinput                   # user:<自分>:rw- があれば OK
```

- GUI の「診断」の「uinput」が「問題ありません」になれば使える。
- **uinput に書けると、どのアプリにでもキー入力を作れる**。`uaccess` なので権限が付くのは前面のセッションのユーザーだけ。
- クリップボードは `wl-copy` / `wl-paste`（パッケージ `wl-clipboard`）、通知は `notify-send`（`libnotify`）、アプリ起動は `gio launch`（`glib2`）、URL を開くのは `xdg-open`（`xdg-utils`）を使う。無ければそのアクションだけが「見つかりません」で失敗する。
- これらは Wayland のセッションに繋ぐので、デーモンの環境に `WAYLAND_DISPLAY` が要る。ターミナルから起動するなら問題ない。systemd のユーザーユニット（§6）で動かすときは、コンポジタの起動時に `systemctl --user import-environment WAYLAND_DISPLAY`（または `dbus-update-activation-environment --systemd WAYLAND_DISPLAY`）を実行しておく。

## 2. デーモンを起動する

```sh
cd daemon
cargo run -p atelier-daemon
# 細かいログ: RUST_LOG=debug cargo run -p atelier-daemon
```

起動すると次のようなログが出る。

```
INFO  atelier_daemon] IPC: 127.0.0.1:xxxxx で待ち受けます（接続ファイル: ~/.config/atelier/daemon.json）
INFO  atelier_daemon::keyboard] キーボードに繋ぎました: /dev/hidrawN (VID=.... PID=.... Vial=6 VIA=9)
INFO  atelier_daemon::app] キーボードの状態: Connected
```

- `PermissionDenied` が出たら §1 の udev ルールが効いていない。
- `Unsupported` は「usage page 0xFF60 はあるが Vial のコマンドに応答しない」（素の VIA ファームなど）。
- デーモンは約2秒ごとに HID を列挙し直すので、抜き挿しは自動で追従する。
- 接続ファイルの場所を変えたいときは `ATELIER_CONFIG_DIR=/path` を付ける（GUI にも同じ値を付ける）。
- 同じ設定ディレクトリのデーモンは1つだけ。動いている間に起動した2つ目は、ログを出してすぐ終了する。
- 手で起動する代わりに、GUI に起動させることもできる。`cargo build -p atelier-daemon` のあと、リポジトリのルートで `ATELIER_DAEMON_PATH=daemon/target/debug/atelier-daemon flutter run -d linux`。この場合デーモンは GUI を閉じても残り、ログは見られない（ログを見たいときは手で起動する）。

> デーモンが起動時にキーボードへ送るのは**読み取りのコマンドだけ**（Vial の ID・定義、VIA のプロトコル版・レイヤー数・キーマップ・レイアウトオプション）。書き込みは GUI から頼まれたときだけ。

### 2.1. 実機なしで動かす（仮想キーボード）

開発用に、実機の代わりに仮想キーボード（50 キー・4 レイヤー）を使える。§1 の udev ルールは要らない。

```sh
# daemon/ で
ATELIER_CONFIG_DIR=/tmp/atelier-dev ATELIER_FAKE_KEYBOARD=1 cargo run -p atelier-daemon

# 別のターミナルで、リポジトリのルートから
ATELIER_CONFIG_DIR=/tmp/atelier-dev flutter run -d linux
```

- `ATELIER_CONFIG_DIR` を分けるのは、普段の `daemon.json`・適用履歴と混ざらないようにするため。CLI を使うときも同じ値を付ける。
- 実機の HID は初期化も列挙もしない。キーマップはメモリ上だけで、デーモンを再起動すると初期状態に戻る（履歴やマクロのファイルは設定ディレクトリに残る）。
- 試せないもの: USB の抜き差し、udev の権限、実ファーム固有の挙動。「診断」の udev / uinput はこの PC の実際の状態を表示する。
- **マクロのテスト実行は本物**。この PC に実際にキーを送り、コマンドを実行する。

## 3. GUI でキーマップを読む

```sh
# 別のターミナルで、リポジトリのルートから
flutter run -d linux
```

1. 左の「キーマップ」を開く。右上の丸い表示に接続中のキーボード名が出る
2. 配列図（vial.json の KLE の配置）にキーが並ぶ。上の「レイヤー 0 / 1 / …」で切り替える
3. 解釈できないキーコード（Tap Dance・マクロなど）は紫の枠で 16 進表示になる。**選び直さない限り触らない**
4. 「診断」で HID / udev / 音声 / uinput の状態が見られる

## 4. キーを1個書いて、Vial で確かめる

> 書き込みはキーボードの EEPROM に保存される。**影響の少ないキー（使っていないレイヤーのキーなど）で試すこと。** 戻すときは同じ手順で元のキーコードを書けばよい（書き込み前の値は確認ダイアログと選択パネルに出る）。

1. GUI で使っていないレイヤー（例: レイヤー 3）を開き、キーを1個選ぶ。下のパネルに「選択中のキー」と今の値（例: `KC_TRNS 0x0001`）が出る。**この値をメモしておく**
2. 右の一覧からキーコードを選ぶ（検索欄に `f13` など）。確認ダイアログで「書き込む」
3. 「書き込みました（読み直して一致を確認済み）」と出れば成功。デーモンは次の順で動いている:
   1. そのキーを読む（VIA `0x04`）→ GUI の表示と違えば書かずに中止（`conflict`）
   2. 書く（VIA `0x05`、そのキーの2バイトだけ）
   3. 読み直して一致を確かめる（違えば `verify_failed`）
4. **デーモンを止めてから** Vial 公式アプリを開き、同じレイヤー・同じキーが変わっていることを確かめる
   - Vial モード（デーモンが HID を手放す機能）はまだ無い。同時に開くと応答を取り違えるおそれがあるので、確認中はデーモンを止める
5. 元に戻す: Vial で戻すか、デーモンと GUI を起動し直して手順 1〜3 でメモした値を書く
   （`KC_TRNS` などは「特殊」タブにある）

### うまくいかないとき

| 症状 | 見るところ |
| --- | --- |
| GUI が「デーモンが動いていません」 | デーモンが起動しているか。`~/.config/atelier/daemon.json` があるか。`ATELIER_CONFIG_DIR` を片方だけに付けていないか |
| 「キーボードを開く権限がありません」 | §1 の udev。`getfacl /dev/hidrawN` |
| 「Vial に対応していないキーボードです」 | Vial ファームか。VIA のみのファームは対象外 |
| 書き込みで「先に変更されていました」 | Vial など別の場所で変わっていた。GUI が読み直したので、表示を確かめてからもう一度 |
| 書き込みで「読み直した値が一致しませんでした」 | キーボードが Vial の unlock 中など。挿し直して再度 |
| `QK_BOOT` が選べない | 仕様。本アプリは unlock の UI を持たないので書かせない（Vial 公式で） |

## 5. マクロを試す

1. GUI の「マクロ」を開き、［追加］でマクロを作る。アクション（例: `notify`「テスト」）を足して［保存］
2. 新規と承認済みマクロの編集は、ダイアログなしでそのまま保存される（［保存］が承認を兼ねる）。承認済みでないマクロでは承認ダイアログが出るので、［詳細を見る］で `.atmacro` の全文を確かめて［承認して保存］。`~/.config/atelier/macros/<id>.atmacro` ができ、承認記録（`approvals.json`）にハッシュが入る
3. ［テスト実行］で1回動かす。結果はスナックバーに出る（成否と失敗理由だけ。テキストやコマンドの出力は出さない）

- `.atmacro` を直接書き換えると「承認後に変更」になって動かない。GUI で開いて［保存］し直す（承認し直す）。
- ユーザー定義アクションは `~/.config/atelier/actions/<id>/` に `action.atact`（JSON）とスクリプト（`run.sh`）を置き、GUI の「ユーザー定義アクション」で［承認］する。ディレクトリ内のファイルを1つでも変える・足す・消すと、再承認するまで実行しない。形式は `protocol/ipc.md` の ActionFile。マクロ画面の「アクション」タブの［新規］で、ひな形（`action.atact` と `run.sh`）を未承認で作れる（［フォルダを開く］で `xdg-open` が開く。編集はアプリの外で行い、そのあと承認する）。
- キー送信のテストは、入力先のアプリ（テキストエディタなど）にフォーカスがある状態で行う。［テスト実行］を押した直後は GUI 自身にフォーカスがあるので、`delay` を先頭に入れて、その間に入力先へ切り替えるとよい。

## 6. 自動起動（参考・インストール後）

```sh
systemctl --user enable --now atelier-daemon.service
journalctl --user -u atelier-daemon.service -f
```

`packaging/linux/atelier-daemon.service` は `/usr/lib/atelier/atelier-daemon` を起動する（deb でインストールした場合）。
