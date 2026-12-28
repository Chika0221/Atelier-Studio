# IPC メッセージ仕様（GUI ↔ デーモン）

> この文書が**正**。変更するときは **この文書 → `fixtures/` → Rust（`atelier-ipc`）→ Dart（`lib/core/ipc/messages.dart`）** の順に直す。
> 背景は仕様書 7.2.2「GUI ↔ デーモン」と `docs/directory-structure.md` §5。

- プロトコルバージョン: **1**
- 状態: 接続・診断・Vialモード・キーボード・キーマップ（全体の読み出し・1キー書き込み・複数キーの［適用］・適用済みの履歴）・マクロ・ユーザー定義アクション・CLI／AI エージェント連携（呼び出し元の申告・ガードレール・承認キュー・監査ログ）。残りは §7 の TODO。
- 2026-12-18: §4.4〜§4.6・§5.3〜§5.4 を追加。**追加だけで既存の形は変えていない**ので、プロトコルバージョンは 1 のまま（古いデーモンは新しい要求に `unknown_method` を返す）。
- 2026-12-19: §4.7 `keymap.apply` と、エラーオブジェクトの任意フィールド `data`（§6）を追加。これも追加だけなのでプロトコルバージョンは 1 のまま。
- 2026-12-19: マクロ・ユーザー定義アクション（§4.8〜§4.16・§5.5〜§5.7・§6 のコード）と、診断の任意フィールド `uinput`（§4.2）を追加。追加だけなのでプロトコルバージョンは 1 のまま。
- 2026-12-19: キーマップの適用済みの履歴（§4.17〜§4.21・§5.8）と、`keymap.apply` の任意の params `history_goto`（§4.7）を追加。追加だけなのでプロトコルバージョンは 1 のまま。
- 2026-12-19: CLI・AI エージェント連携（§4.22〜§4.27・§5.9〜§5.10）。hello の呼び出し元の申告（§4.1）、`keymap.get` の `revision`（§4.5）、`keymap.apply` の `dry_run` / `base_revision` / `command` / `wait_secs` と result の `guard` など（§4.7）、`history.undo_now` / `history.redo_now`、承認キュー（`approval.*`）、`audit.list`、エラーコード 3 つ（§6）、`history.changed` の任意フィールド（§5.8）を追加。追加だけなのでプロトコルバージョンは 1 のまま。
- 2026-12-22: マクロ・ユーザー定義アクションのインポート・エクスポート（§4.28〜§4.30）を追加。`.atpack` の中身は GUI がファイルに読み書きし、デーモンとは JSON でやり取りする。認証後の 1 行の上限を 1 MiB から 40 MiB に拡大（認証前は 1 MiB のまま）。追加だけなのでプロトコルバージョンは 1 のまま。
- 2026-12-22: ユーザー定義アクションのひな形づくり `action.create`（§4.31）と、`action.get` の `ActionDetail` の任意フィールド `dir`（§4.14）を追加。追加だけなのでプロトコルバージョンは 1 のまま。
- 2026-12-24: アプリ別音量（`audio.list` / `audio.set_volume` / `audio.set_mute`、§4.32〜§4.34）とイベント `audio.changed`（§5.11）を追加。追加だけなのでプロトコルバージョンは 1 のまま。
- 2026-12-24: CLI・エージェントからのマクロの保存・削除・実行（§4.35〜§4.37。`macro.request_apply` / `macro.request_test` / `approval.approve_macro`、`Pending` の任意フィールド `macro`）を追加。あわせて CLI からの `macro.plan` と、対話的な CLI からの `macro.test` を通すようにした。追加だけなのでプロトコルバージョンは 1 のまま。
- 2026-12-25: 試し打ち（`keymap.apply` の任意の params `trial_secs` と result `trial`、§4.38〜§4.40 `trial.get` / `trial.keep` / `trial.revert`、§5.12〜§5.14 のイベント）を追加。追加だけなのでプロトコルバージョンは 1 のまま（エラーコードは増やさず `conflict` を使う）。
- 2026-12-28: 承認を待たない要求（`keymap.apply` / `history.redo_now` / `macro.request_apply` / `macro.request_test` の任意の params `no_wait`。§4.41）と `approval.status`（§4.42）を追加。追加だけなのでプロトコルバージョンは 1 のまま。

---

## 1. トランスポート

| 項目 | 内容 |
| --- | --- |
| 経路 | `127.0.0.1` の TCP。デーモンが listen、GUI が connect |
| 形式 | **JSON Lines**（UTF-8、1行に1メッセージ、改行は `\n`） |
| 接続数 | GUI は1プロセスなので通常1本。デーモンは複数接続を拒否しない |
| 寿命 | GUI が閉じたら切断。デーモンは切断を異常扱いしない |

### 1.1. 接続ファイル（`daemon.json`）

デーモンは起動時に空きポートで listen し、ポート番号とトークンをユーザー設定ディレクトリに書く。GUI はこれを読んで接続する。

- 置き場所: Linux `~/.config/atelier/daemon.json` / Windows `%APPDATA%\atelier\daemon.json`
- 権限: 本人だけが読める（Linux は `0600`）
- 開発・テスト用に、環境変数 `ATELIER_CONFIG_DIR` があればそのディレクトリを使う（デーモン・GUI の両方が見る）

```json
{"protocol_version": 1, "port": 51234, "token": "3f9c…（ランダム32バイトの hex）", "pid": 4321}
```

| キー | 型 | 内容 |
| --- | --- | --- |
| `protocol_version` | int | デーモンが話すバージョン |
| `port` | int | listen 中のポート |
| `token` | string | 接続トークン。デーモン起動ごとに作り直す |
| `pid` | int | デーモンのプロセスID（GUI が「ファイルはあるが死んでいる」を見分ける用） |

---

## 2. メッセージの種類

メッセージは3種類。キーの有無で見分ける。

| 種類 | 向き | 見分け方 |
| --- | --- | --- |
| 要求 (request) | GUI → デーモン | `id` と `method` がある |
| 応答 (response) | デーモン → GUI | `id` があり、`result` か `error` のどちらか一方がある |
| イベント (event) | デーモン → GUI | `event` がある（`id` は無い） |

```jsonc
// 要求
{"id": 1, "method": "diagnostics.get", "params": {}}
// 応答（成功）
{"id": 1, "result": { … }}
// 応答（失敗）
{"id": 1, "error": {"code": "unknown_method", "message": "…"}}
// イベント
{"event": "vial_mode.changed", "data": {"active": true}}
```

- `id` は GUI が振る整数。接続ごとに1から増やす。応答は同じ `id` で返る。**応答の順序は要求の順序と一致するとは限らない**。
- `params` は省略不可（無ければ `{}`）。
- 未知のキーは**無視する**（前方互換のため。両側とも）。

---

## 3. 接続手順

1. GUI が `daemon.json` を読んで接続する
2. **最初の要求は必ず `hello`**。それ以外が来たらデーモンは `unauthorized` を返して切断する
3. `hello` が成功したら、以降の要求とイベントの受信が始まる

```mermaid
sequenceDiagram
    participant G as GUI
    participant D as デーモン
    G->>D: connect 127.0.0.1:port
    G->>D: {"id":1,"method":"hello","params":{"token":"…","protocol_version":1,"client":"atelier_studio"}}
    alt トークン・バージョンが合う
        D-->>G: {"id":1,"result":{"protocol_version":1,"daemon_version":"0.1.0"}}
        D-->>G: イベント（以降、随時）
    else トークン不一致
        D-->>G: {"id":1,"error":{"code":"unauthorized",…}}
        D--xG: 切断
    else バージョン不一致
        D-->>G: {"id":1,"error":{"code":"version_mismatch",…}}
        D--xG: 切断
    end
```

---

## 4. 要求一覧

### 4.1. `hello`

接続の認証とバージョン確認。

| params | 型 | 内容 |
| --- | --- | --- |
| `token` | string | `daemon.json` の `token` |
| `protocol_version` | int | GUI が話すバージョン |
| `client` | string | クライアント名（ログ用） |
| `kind` | string? | 呼び出し元の種類 `gui` / `cli`（2026-12-19 追加。省略は `gui`） |
| `interactive` | bool? | 標準入力が TTY か（CLI だけ。省略は `false`） |
| `agent_session` | bool? | 環境変数 `ATELIER_AGENT_SESSION=1` があるか（CLI だけ。省略は `false`） |

**呼び出し元の区別**（上位仕様 7.7.5.2）: デーモンは `kind: "cli"` かつ（`interactive: false` または `agent_session: true`）の接続を**非対話（エージェント）**として扱う。それ以外の CLI は**対話的**、`gui`（省略を含む）は人が操作する GUI。ガードレールの強さ（§4.22）・承認の要否（§4.7・§4.26）・履歴と監査ログの出どころ（`gui` / `cli` / `agent`）はこれで決まる。**申告は信用する**（悪意あるエージェントは想定しない。上位仕様 7.7.5.1）。

| result | 型 | 内容 |
| --- | --- | --- |
| `protocol_version` | int | デーモンが話すバージョン |
| `daemon_version` | string | デーモンのバージョン（表示用） |

エラー: `unauthorized` / `version_mismatch`

### 4.2. `diagnostics.get`

デーモンが持っている最新の診断結果を返す（仕様書 7.6「診断」。HID を開くのはデーモンだけなので GUI は問い合わせるだけ）。

params: なし

| result | 型 | 内容 |
| --- | --- | --- |
| `hid` | Check | キーボード（Raw HID `0xFF60`）が開けるか |
| `audio` | Check | 音量制御が使えるか（Linux: `pactl info`、Windows: Core Audio） |
| `udev` | Check | udev ルールが入っているか（Windows では `not_applicable`） |
| `uinput` | Check? | マクロのキー送信用に `/dev/uinput` へ書けるか（Windows では `not_applicable`）。2026-12-19 追加。古いデーモンは送らない |

**Check**

| キー | 型 | 内容 |
| --- | --- | --- |
| `status` | string | `ok` / `error` / `not_applicable` |
| `code` | string? | `status` が `error` のときの理由（下表） |
| `message` | string? | 人が読む説明（GUI はそのまま表示してよい） |

| 項目 | `code` の値 |
| --- | --- |
| `hid` | `not_found`（見えない）/ `permission_denied`（見えるが開けない）/ `unsupported`（開けたが Vial に応答しない。2026-12-18 追加）/ `device_error`（通信・定義の読み込みに失敗。2026-12-18 追加）/ `closed_by_vial_mode`（Vialモード中で閉じている） |
| `audio` | `pactl_not_found` / `pulse_unavailable`（pipewire-pulse 等が動いていない）/ `core_audio_failed` |
| `udev` | `rule_missing` |
| `uinput` | `not_found`（`/dev/uinput` が無い。`uinput` モジュールが読み込まれていない）/ `permission_denied`（書けない。udev ルールが無い） |

### 4.3. `vial_mode.get`

Vialモード中かを返す（仕様書 7.4.1「Vialモード」）。GUI はキーマップ画面を読み取り専用にするかの判断に使う。

params: なし

| result | 型 | 内容 |
| --- | --- | --- |
| `active` | bool | Vialモード中なら `true` |

> Vialモードは手動で切り替える（`vial_mode.set`。自動検知は未実装）。

### 4.3.1. `vial_mode.set`

Vialモードに入る / 抜ける（2026-12-24 追加）。`gui` と `cli`（エージェントを含む）から呼べる。書き込みではないので承認は要らない（2026-12-25 に CLI を追加。CLI からの切り替えは監査ログに `vial_mode.on` / `vial_mode.off` として残る）。

| params | 型 | 内容 |
| --- | --- | --- |
| `active` | bool | `true` で入る、`false` で抜ける |

result は `vial_mode.get` と同じ（切り替えた後の状態）。今と同じ値を指定したら成功として何もしない（イベントも送らない）。

- 入る: デーモンはキーボードの HID を閉じ、抜けるまで再列挙も送信もしない。`keyboard.get` の `status` は `closed_by_vial_mode`、診断の `hid` は `error` / `closed_by_vial_mode` になる。`keymap.get`・書き込み・`history.*` は `vial_mode_active`。`vial_mode.changed` → `keyboard.changed` の順に送る。通知の停止（`0xD2`）は、ファーム側の形式が未確定なので送っていない。
- 抜ける: 列挙し直して開き、Vial 側で変えられた分は履歴に `external` として取り込む。`keyboard.changed`（と必要なら `history.changed`）を送った後に `vial_mode.changed` を送る。

エラー: `invalid_params`。入るときに試し打ちを戻せなければ、そのエラー（§4.38）

### 4.4. `keyboard.get`

デーモンが見つけた Vial キーボードと、その接続状態を返す。

- キーボードは **VID/PID で決め打ちせず**、Raw HID の usage page `0xFF60` / usage `0x61` のインターフェースを探し、Vial のコマンド（`0xFE 0x00`）に応答するものを使う。複数あれば最初に応答したもの。
- デーモンは抜き挿しを約2秒ごとの列挙で見ている。変わったら §5.3 を送る。

params: なし

| result | 型 | 内容 |
| --- | --- | --- |
| `status` | string | `connected` / `not_found` / `permission_denied` / `unsupported` / `error` / `closed_by_vial_mode`（2026-12-24 追加） |
| `message` | string? | `connected` 以外のときの説明（GUI はそのまま表示してよい） |
| `keyboard` | Keyboard? | `connected` のときだけ |

| `status` | 意味 |
| --- | --- |
| `connected` | 開けて、Vial の定義も読めた |
| `not_found` | usage page `0xFF60` のデバイスが無い |
| `permission_denied` | 見えるが開けない（Linux なら udev ルールが無い） |
| `closed_by_vial_mode` | Vialモードのため手放している（未接続のエラーではない） |
| `unsupported` | 開けたが Vial のコマンドに応答しない（素の VIA ファームなど） |
| `error` | 開けたが通信や定義の読み込みに失敗した |

**Keyboard**

| キー | 型 | 内容 |
| --- | --- | --- |
| `name` | string | 表示名。vial.json の `name`、無ければ USB の製品名 |
| `manufacturer` | string? | USB の製造者名 |
| `product` | string? | USB の製品名 |
| `vendor_id` | int | USB VID（表示用。判定には使わない） |
| `product_id` | int | USB PID（表示用） |
| `path` | string | OS のデバイスパス（表示・ログ用） |
| `via_protocol` | int | VIA プロトコル（Vial ファームは 9） |
| `vial_protocol` | int | Vial プロトコル（6 以上ならキーコードは v6） |
| `keyboard_uid` | string | Vial のキーボード UID（16桁の hex） |

### 4.5. `keymap.get`

配列定義と全レイヤーのキーマップを、**毎回キーボードから読み直して**返す（正は EEPROM。上位 6.3）。GUI は画面を開いたとき・§5.1 で Vialモードを抜けたとき・§5.3 で繋がり直したときに呼ぶ。

params: なし

| result | 型 | 内容 |
| --- | --- | --- |
| `layers` | int | レイヤー数（VIA `0x11`） |
| `rows` | int | マトリクスの行数（vial.json `matrix.rows`） |
| `cols` | int | マトリクスの列数（vial.json `matrix.cols`） |
| `keycode_version` | int | キーコード表のバージョン `5` / `6`（`vial_protocol >= 6` なら 6） |
| `layout` | Layout | 配列図 |
| `keymap` | int[][][] | `keymap[layer][row][col]` = キーコード（16bit） |
| `revision` | string? | キーマップ全体のハッシュ（2026-12-19 追加。16 桁の hex）。レイヤー数・行数・列数と全キーコードを順に流した SHA-256 の先頭 8 バイト。`keymap.apply` の `base_revision` に渡すと、読んだ後に実機が変わっていたら書かない（G2。CLI の `keymap export` が YAML に入れる）。古いデーモンは送らない |

**Layout**

| キー | 型 | 内容 |
| --- | --- | --- |
| `keys` | Key[] | 配列図のキー（vial.json の KLE を解釈したもの。decal・エンコーダは含めない） |
| `labels` | Label[] | レイアウトオプション（vial.json `layouts.labels`）。無ければ空 |
| `choices` | int[] | 各レイアウトオプションの現在の選択（VIA `layout_options` を分解したもの）。`labels` と同じ長さ |

**Key**（座標の単位は KLE の 1u）

| キー | 型 | 内容 |
| --- | --- | --- |
| `row` / `col` | int | マトリクス座標 |
| `x` / `y` / `w` / `h` | number | 左上と幅・高さ |
| `r` / `rx` / `ry` | number | 回転角（度・時計回り）と回転の中心。回転しないキーは `r` = 0 |
| `layout_index` / `layout_option` | int? | レイアウトオプションに属するキーだけ。GUI は `choices[layout_index] == layout_option` のキーだけを描く |

**Label**

| キー | 型 | 内容 |
| --- | --- | --- |
| `name` | string | オプション名 |
| `options` | string[] | 選択肢名。空ならオン / オフ |

エラー: `not_connected` / `device_error`

### 4.6. `keymap.set_key`

**キー1個**のキーコードを EEPROM に書く（VIA `0x05` dynamic_keymap_set_keycode）。他のキーには触らない。

デーモンの手順:

1. 範囲を確かめる（`layer < layers`、`(row, col)` が配列図に載っているキー）。だめなら `invalid_params`
2. `QK_BOOT` なら `forbidden_keycode`（Vial の unlock を要する操作は本アプリでは行わない）
3. **書く前に読む**（VIA `0x04`）。`expected` と違えば `conflict`（Vial などで先に変えられている。何も書かない）
4. 読んだ値が既に `keycode` なら書かずに成功（`written: false`）
5. 書く（VIA `0x05`）
6. **書いた後に読み直す**。`keycode` と違えば `verify_failed`
7. 成功したら §5.4 を全接続に送る

| params | 型 | 内容 |
| --- | --- | --- |
| `layer` / `row` / `col` | int | 書く位置 |
| `keycode` | int | 書くキーコード（0〜65535） |
| `expected` | int | GUI が表示している現在の値。手順 3 の照合に使う |

| result | 型 | 内容 |
| --- | --- | --- |
| `layer` / `row` / `col` | int | 書いた位置 |
| `before` | int | 書く前に読んだ値 |
| `after` | int | 書いた後に読み直した値（= `keycode`） |
| `written` | bool | 実際に書いたか（既に同じ値なら `false`） |

エラー: `invalid_params` / `not_connected` / `vial_mode_active` / `forbidden_keycode` / `conflict` / `verify_failed` / `device_error`

> 上位仕様 7.3.2 の「下書き → ［適用］」は §4.7 `keymap.apply` を使う。本要求は CLI などから1キーだけ書く用に残している。

### 4.7. `keymap.apply`

**複数キー**をまとめて書く（上位仕様 7.3.2「下書きと［適用］」）。GUI の［適用］はこれを使う。
食い違いの検出は**キーごとの `expected`** で行う（`base_revision` は使わない。デーモンはキーマップを持たないため）。

デーモンの手順:

1. **全件を検証する**。`changes` が空・同じ位置が2回以上・範囲外・配列図に無いキーなら `invalid_params`、`QK_BOOT` が1件でもあれば `forbidden_keycode`。どちらも**何も書かない**
2. **全件を書く前に読む**（VIA `0x04`）。1件でも `expected` と違えば `conflict`（**何も書かない**）。`error.data.conflicts` に食い違ったキーを全部入れる
3. `changes` の順に1件ずつ: 読んだ値が既に `keycode` なら書かない（`written: false`）。違えば書いて（VIA `0x05`）読み直し、一致を確かめる
4. 途中で `verify_failed` / `device_error` になったら**そこで止める**（巻き戻さない）。`error.data` に、それまでに処理できたキー（`applied`）と止まったキー（`failed`）を入れる
5. 実際に書いたキー（`written: true`）それぞれについて §5.4 を全接続に送る。**途中で止まった場合も、書けた分は送る**

| params | 型 | 内容 |
| --- | --- | --- |
| `changes` | Change[] | 書くキー（1件以上。同じ位置は1回だけ） |
| `history_goto` | int? | この下書きが**履歴のどの位置を開いたものか**（§4.21 の `cursor`）。2026-12-19 追加。書き終えた全体の状態がその位置の状態とちょうど同じなら、新しい1件を足さず**現在地をその位置へ動かす**（goto として記録。Redo 側を残す）。違えば無視して新しい1件にする。古いデーモンは無視する |
| `dry_run` | bool? | `true` なら**何も書かず**、書いたらどうなるか（各キーの `before` / `after`、`written` は常に `false`）とガードレールの結果（§4.22）を返す。検証・`expected` の照合・`base_revision` の照合はやる（CLI の `keymap diff`）。2026-12-19 追加 |
| `base_revision` | string? | §4.5 の `revision`。今の実機の revision と違えば `conflict`（`error.data` は下の表）。2026-12-19 追加 |
| `command` | string? | CLI が付ける説明（`keymap apply km.yaml`）。承認ダイアログ・監査ログに出る。2026-12-19 追加 |
| `wait_secs` | int? | 非対話のときの承認待ちの上限秒数（既定 120、1〜600）。2026-12-19 追加 |
| `trial_secs` | int? | **試し打ち**にする秒数（5〜600。§4.38）。範囲外は `invalid_params`。`dry_run` では無視する。2026-12-25 追加。**古いデーモンはこのキーを無視して普通に書く**ので、CLI は先に `trial.get` が通ることを確かめる |
| `no_wait` | bool? | 承認待ちに入ったら、待たずに ID を返してもらう（§4.41。既定 `false`、`false` なら送らない）。2026-12-28 追加 |

**Change**

| キー | 型 | 内容 |
| --- | --- | --- |
| `layer` / `row` / `col` | int | 書く位置 |
| `keycode` | int | 書くキーコード（0〜65535） |
| `expected` | int | GUI が思っている今の値（読み込んだ実機の値）。手順 2 の照合に使う |

| result | 型 | 内容 |
| --- | --- | --- |
| `changes` | Applied[] | `params.changes` と同じ順。形は §4.6 の result と同じ（`layer` / `row` / `col` / `before` / `after` / `written`） |
| `dry_run` | bool? | `dry_run` で呼んだときだけ `true`（2026-12-19 追加） |
| `guard` | GuardReport? | ガードレールの結果（§4.22）。**CLI からの呼び出しにだけ**付く（2026-12-19 追加） |
| `approval_id` | string? | 承認を経て書いたときの承認 ID（§4.23。履歴の `approval` と同じ。2026-12-19 追加） |
| `history_id` | int? | 書いた結果の履歴の項目（§4.17。履歴の記録位置。2026-12-19 追加） |
| `trial` | TrialStatus? | 試し打ちを始めたときだけ（§4.38。1キーも書かなかったときは付かない）。2026-12-25 追加 |

**呼び出し元で変わること**（2026-12-19。詳しくは §4.22）

| 呼び出し元 | `dry_run` でない `keymap.apply` の動き |
| --- | --- |
| GUI | 従来どおりその場で書く（ガードレールの検査は付けない。`QK_BOOT` の `forbidden_keycode` は従来どおり） |
| 対話的な CLI | ガードレールを**警告つき**で通し、その場で書く（端末での `y/N` は CLI が済ませている）。`source` は `cli` |
| 非対話（エージェント） | ガードレールが止める（`guardrail_blocked`）か、**承認待ちに入って応答を保留する**（§4.23。承認・却下・期限切れのときに同じ `id` で応答する）。`source` は `agent` |

CLI からの `keymap.set_key` は内部的に1件の `keymap.apply` として扱う（承認・履歴・監査の経路を1本にするため）。

エラー: `invalid_params` / `not_connected` / `vial_mode_active` / `forbidden_keycode` / `conflict` / `verify_failed` / `device_error`

**エラーの `data`**（§6。無いこともあるので GUI は無くても動くこと）

| `code` | `data` | 内容 |
| --- | --- | --- |
| `conflict` | `{"conflicts": Conflict[]}` | 食い違ったキー。Conflict = `layer` / `row` / `col` / `expected` / `actual`（読んだ値） |
| `conflict`（`base_revision` の不一致） | `{"revision_mismatch": true, "actual_revision": string}` | 2026-12-19 追加。CLI は終了コード 9 にする |
| `guardrail_blocked` | `{"findings": Finding[]}` | 止めた検査（§4.22）。2026-12-19 追加 |
| `verify_failed` / `device_error` | `{"applied": Applied[], "failed": Pos}` | `applied` = 止まる前に処理できたキー（`written: false` を含む）。`failed` = 止まったキー（`layer` / `row` / `col`）。手順 2 の読み出し中に通信が切れたときも `applied: []` で入れる |

```jsonc
// 2件目の読み直しが一致しなかった（1件目は書けている）
{"id":8,"error":{"code":"verify_failed","message":"…","data":{
  "applied":[{"layer":0,"row":0,"col":0,"before":4,"after":41,"written":true}],
  "failed":{"layer":0,"row":0,"col":1}}}}
```

> GUI は失敗したら `keymap.get` で読み直し、書けた分は実機側に入ったものとして下書きから外す。

**履歴への記録**（§4.17。2026-12-19 追加）: 1キー以上書けたら（途中で `verify_failed` で止まった場合も、書けた分を）呼び出し元（§4.1）に応じた `source`（GUI は `gui`、対話できる CLI は `cli`、エージェントは `agent`）の1件として記録し、§5.8 を送る。デーモンのトレイの［直前の変更を戻す］（IPC を通らない）も、人が操作するので `gui` として扱う（監査ログの `command` は `tray.undo`）。§4.6 `keymap.set_key` も同じ（1キーで1件）。`device_error` で止まったときはキーボードを読めないので記録しない（次に繋がったときの外部変更の取り込みで `external` として入る）。

### マクロ・ユーザー定義アクションの共通事項（§4.8〜§4.16）

上位仕様 7.3.3。マクロは「名前付きの直列のアクション列」で、**デーモンだけが実行する**。

**保存場所**（`<config>` は §1.1 の設定ディレクトリ。`ATELIER_CONFIG_DIR` を優先）

| パス | 中身 | 書くのは |
| --- | --- | --- |
| `<config>/macros/<id>.atmacro` | マクロ1個（JSON。下の MacroFile） | デーモン（`macro.apply` だけ） |
| `<config>/actions/<id>/action.atact` | ユーザー定義アクションの定義（JSON。下の ActionFile） | 人・AI（直接置く）。ひな形はデーモン（`action.create` だけ） |
| `<config>/actions/<id>/run.sh` など | ActionFile の `run` が指すスクリプト | 人・AI（直接置く） |
| `<config>/approvals.json` | 承認の記録（ハッシュ） | デーモンだけ |

**ID**: `^[a-z0-9][a-z0-9_-]{0,63}$`。マクロはファイル名の `<id>`、アクションはディレクトリ名。

**plan → apply の2段は常に必要**で、`plan_id` なしで書く口は無い（デーモンの契約は変わらない）。承認ダイアログを出すかは GUI が決める（2026-12-21）: 自分の GUI 編集では［保存］操作自体を承認とみなし、新規と承認済みマクロの編集保存はダイアログなしで plan → apply する。承認済みでない（`unapproved` / `modified`）マクロの保存・その複製の保存・マクロの削除・ユーザー定義アクションの承認と削除はダイアログを出す。

1. GUI が `macro.plan` / `action.plan` を送る。デーモンは検証して、承認画面に出す全文と短命の `plan_id` を返す（**何も書かない**）
2. GUI が（必要なら）承認ダイアログを出し（全文は［詳細を見る］で確認できる）、ユーザーが承認したら［保存］操作を承認とみなして `macro.apply` / `action.apply` に `plan_id` を渡す
3. `plan_id` は **10 分で失効し、1回使ったら（失敗しても）無効**。失効・未知・使用済みは `plan_expired`
4. apply の直前に、plan のときの前提（マクロは `base_revision`、アクションはディレクトリのハッシュ）と今のファイルを照合し、違えば `conflict`（何も書かない）

**ハッシュと実行前の照合**（ガードレールはデーモン側の1枚）

- マクロ: 承認時に `.atmacro` の内容の SHA-256 を記録する。**実行前に照合し、記録が無ければ `approval_required`、違えば `hash_mismatch` で実行しない**（承認を経ずに直接書き換えたファイルは動かない）
- ユーザー定義アクション: 承認時に**ディレクトリ内の全ファイル**（相対パス＋内容。追加・削除も不一致になる）の SHA-256 を記録する。実行前（マクロの開始前と、そのアクションの直前）に照合し、違えば実行せず `hash_mismatch`、あわせて §5.7 `action.changed`（`status: "modified"`）を送る。シンボリックリンクを含むディレクトリは `invalid`（リンク先の変更をハッシュで捕まえられないため）
- **revision**: マクロ単位。`.atmacro` の内容の SHA-256（hex 64 文字）。ファイルが無ければ revision も無い

**状態**（MacroStatus / ActionStatus）

| 値 | 意味 | 実行 |
| --- | --- | --- |
| `approved` | 承認記録と一致 | できる |
| `unapproved` | 承認記録が無い（直接置かれた） | できない（`approval_required`） |
| `modified` | 承認後に書き換えられた | できない（`hash_mismatch`） |
| `invalid` | 読めない・スキーマに合わない | できない（`invalid_definition`） |
| `removed` | （§5.7 の `action.changed` だけ）削除された | — |

**MacroFile**（`.atmacro` の中身。`macro.plan` の `before` / `after` もこの形の全文）

```json
{
  "format": 1,
  "id": "polite",
  "name": "選択した文を敬語に",
  "actions": [
    {"type": "transform_paste", "command": "claude -p \"敬語にして\"", "timeout_ms": 90000}
  ]
}
```

| キー | 型 | 内容 |
| --- | --- | --- |
| `format` | int | 形式のバージョン。今は `1`（知らない値のファイルは `invalid`） |
| `id` | string | ファイル名の `<id>` と同じ |
| `name` | string | 表示名（1〜100 文字） |
| `actions` | Action[] | 1〜100 個。上から順に実行し、1つ失敗したらそこで止める |

**Action**（`type` で見分ける）

| `type` | フィールド | 動き |
| --- | --- | --- |
| `send_keys` | `keys`: string[]（1〜8 個） | 同時押し。`keys` の順に押し、逆順に離す。キー名は QMK 風（下表） |
| `paste_text` | `text`: string, `expand`?: bool | クリップボードに入れて `Ctrl+V`。**実行後に元のクリップボードの内容を戻す**。`expand` が `true` のときだけ `text` の `{…}` を実行時に置き換える（下の「差し込み」） |
| `open_app` | `app`: string | アプリを起動する（終了は待たない）。Linux はデスクトップエントリ（`<app>.desktop`）を `gio launch` で、無ければ PATH の実行ファイルを引数なしで起動。Windows はアプリ名（`notepad` など）か実行ファイルの絶対パスを `ShellExecuteW` で起動 |
| `open_url` | `url`: string | URL を既定のアプリ（ブラウザ・メーラー）で開く（終了は待たない）。Linux は `xdg-open` に引数として渡し、Windows は `ShellExecuteW` に渡す（どちらもシェルを通さない）。下の「URL」 |
| `media` | `command`: string | メディア・音量キーを1回送る。`command` は `play_pause` / `next` / `previous` / `volume_up` / `volume_down` / `mute` |
| `run_command` | `command`: string, `timeout_ms`?: int | Linux は `sh -c`、Windows は PowerShell（`powershell.exe -NoProfile -NonInteractive -Command`。入出力は UTF-8）。**後続のアクションは終了を待つ**。既定 30 秒でタイムアウトし、子孫ごと kill（Linux はプロセスグループ、Windows は Job Object）して失敗。終了コード ≠ 0 も失敗 |
| `transform_paste` | `command`: string, `timeout_ms`?: int | `Ctrl+C` で選択をコピー → `command` の stdin に渡す → stdout（末尾の改行1つは落とす）を貼り付け → クリップボードを戻す。既定 60 秒でタイムアウト |
| `delay` | `ms`: int（0〜600000） | 待つ |
| `notify` | `text`: string, `title`?: string | デスクトップ通知（Linux は `notify-send`、Windows はタスクトレイからの通知 `Shell_NotifyIconW`） |
| `custom` | `action`: string, `params`?: object | ユーザー定義アクションを呼ぶ。`params` は ActionFile の `params` の定義に合うこと（未知の引数・必須の欠け・型違いは plan で `invalid_params`） |
| `call_macro` | `macro`: string（マクロ ID） | 別のマクロのアクション列をここで実行し、終わってから次に進む。下の「マクロの呼び出し」 |

- `timeout_ms` は 1〜3600000。
- **キー名**: `KC_` は付けても付けなくてもよく、大文字小文字は問わない。英数字 `A`〜`Z` `0`〜`9`、`ENT`/`ENTER`、`ESC`/`ESCAPE`、`BSPC`、`TAB`、`SPC`/`SPACE`、`MINS` `EQL` `LBRC` `RBRC` `BSLS` `SCLN` `QUOT` `GRV` `COMM` `DOT` `SLSH`、`CAPS`、`F1`〜`F24`、`PSCR` `SCRL` `PAUS` `INS` `HOME` `PGUP` `DEL` `END` `PGDN`、`RGHT`/`RIGHT` `LEFT` `DOWN` `UP`、`APP`、テンキー `P0`〜`P9` など、修飾 `LCTL` `LSFT` `LALT` `LGUI` `RCTL` `RSFT` `RALT` `RGUI`（`LCTRL`・`LEFT_CTRL` なども可）。メディアキーなど HID キーボードページ外のものは使えない。正確な一覧は `daemon/crates/atelier-core/src/macros.rs` の `KEY_NAMES`
- 貼り付け・コピーは `Ctrl+V` / `Ctrl+C` を送る（端末アプリなど `Ctrl+Shift+V` が必要なアプリでは貼り付けられない）。
- **URL**（2026-12-23 追加）: スキームは `http` / `https` / `mailto` だけ（大文字小文字は問わない）。`http` / `https` は `//` とホストが必要。空白・制御文字は不可（空白は `%20`）。4096 バイトまで。それ以外（`file:`・`javascript:` など）は plan で `invalid_params`。`open_url` の `url` には差し込みをしない。
- **差し込み**（2026-12-23 追加。`paste_text` の `expand: true`）: `expand` の既定は `false` で、省略したマクロの動きと `.atmacro` の内容（ハッシュ）は以前と同じ。

  | 書き方 | 置き換わるもの |
  | --- | --- |
  | `{date}` | 実行時のローカルの日付 `YYYY-MM-DD` |
  | `{time}` | 実行時のローカルの時刻 `HH:MM` |
  | `{datetime}` | `YYYY-MM-DD HH:MM` |
  | `{clipboard}` | 実行時のクリップボードのテキスト（テキストが無ければ `execution_failed`） |
  | `{{` / `}}` | `{` / `}` そのもの |

  未知の `{名前}` と、対になっていない `{` / `}` は plan で `invalid_params`。置き換えた中身はもう一度は展開しない。Linux の時刻は `date` コマンドで読む。
- **メディア・音量**（2026-12-23 追加）: Linux はキー送信と同じ仮想キーボード（`/dev/uinput`）で `KEY_PLAYPAUSE` / `KEY_NEXTSONG` / `KEY_PREVIOUSSONG` / `KEY_VOLUMEUP` / `KEY_VOLUMEDOWN` / `KEY_MUTE` を送る（OS のショートカットや音量表示がそのまま効く）。実際の動きは OS 側の割り当てによる。`mute` は出力のミュートの切り替え。
- **マクロの呼び出し**（2026-12-23 追加。`call_macro`）
  - plan で、呼び先（その先も）が存在して読めること、**循環が無い**こと（自分自身・A→B→A）、呼び出しの深さが **8 マクロ**（呼び元を含む）以内であることを確かめる。だめなら `invalid_params`。
  - **呼び元の承認は呼び先の承認を含まない。** 実行の開始前に、呼び先すべて（とそれらが呼ぶユーザー定義アクション）を承認記録と照合し、1つでも承認済みでなければ**何も実行せず** `approval_required` / `hash_mismatch`。各呼び出しの直前にも照合する。実行時も循環と深さを確かめる（`invalid_definition`）。
  - 失敗の `message` は「n 番目のアクション（call_macro）: …」の形で入れ子になる。`macro.executed` は呼び元の1件だけ。

**ActionFile**（`actions/<id>/action.atact` の中身）

```json
{
  "format": 1,
  "name": "OBS のシーン切替",
  "description": "obs-cmd でシーンを切り替える",
  "params": [
    {"name": "scene", "type": "string", "required": true, "description": "シーン名"},
    {"name": "fade", "type": "number", "default": 300}
  ],
  "run": {"linux": "run.sh", "windows": "run.ps1"},
  "timeout_ms": 30000
}
```

| キー | 型 | 内容 |
| --- | --- | --- |
| `format` | int | `1` |
| `name` | string | 表示名 |
| `description` | string? | 説明 |
| `params` | Param[] | 引数の定義（並び順がフォームの並び順） |
| `run` | object | OS 別のスクリプト（ディレクトリからの相対パス。`..` や絶対パスは不可）。キーは `linux` / `windows` |
| `timeout_ms` | int? | 既定 30000 |

**Param**: `name`（`^[a-z][a-z0-9_]{0,31}$`）/ `type`（`string` / `number` / `boolean` / `choice`）/ `required`?（既定 false）/ `description`? / `default`?（型に合う値）/ `choices`?（`type: "choice"` のとき必須。string[]）

**スクリプトの実行**: Linux は `sh <run.linux>`、作業ディレクトリはアクションのディレクトリ。引数は**環境変数** `ATELIER_ARG_<NAME を大文字>` で渡す（シェル文字列に埋め込まない）。値は string / choice はそのまま、number は JSON の数値表記、boolean は `true` / `false`。省略された引数は `default` があればその値、無ければ環境変数を設定しない。ほかに `ATELIER_ACTION_ID` と `ATELIER_ACTION_DIR` を渡す。終了コード ≠ 0・タイムアウトは失敗。

**プライバシー**（上位 G9）: 応答・イベント・ログに、クリップボードの中身・貼り付けたテキスト・変換前後のテキスト・コマンドの出力を**入れない**。`macro.executed` は ID と成否・失敗理由だけ。

### 4.8. `macro.list`

マクロの一覧。`<config>/macros/*.atmacro` を毎回読み直す。

params: なし

| result | 型 | 内容 |
| --- | --- | --- |
| `macros` | MacroSummary[] | ID 順 |

**MacroSummary**: `id` / `name`（読めないファイルは `id` と同じ）/ `revision` / `status`（MacroStatus）/ `action_count`（int。`invalid` は 0）/ `message`?（`invalid` の理由など）

### 4.9. `macro.get`

| params | 型 | 内容 |
| --- | --- | --- |
| `id` | string | マクロ ID |

| result | 型 | 内容 |
| --- | --- | --- |
| `macro` | Macro | `{id, name, actions}`（MacroFile から `format` を除いたもの） |
| `revision` | string | 今のファイルの revision |
| `status` | string | MacroStatus（`invalid` にはならない。そのときはエラー） |

エラー: `not_found` / `invalid_definition`

### 4.10. `macro.plan`

マクロの新規作成・変更・削除の計画を立てる（**書かない**）。

| params | 型 | 内容 |
| --- | --- | --- |
| `op` | string | `create` / `update` / `delete` |
| `macro` | Macro? | `create` / `update` のとき。`update` は `macro.id` の既存ファイルを置き換える（ID の変更は delete + create） |
| `id` | string? | `delete` のとき |
| `base_revision` | string? | `update` / `delete` のとき必須。GUI が読み込んだときの revision |

検証: スキーマ（上の MacroFile・Action）、`custom` の `action` が存在し `params` が定義に合うこと、`call_macro` の呼び先（上の「マクロの呼び出し」）、`create` は同じ ID のファイルが無いこと（あれば `conflict`）、`update` / `delete` はファイルがあること（無ければ `not_found`）と `base_revision` が今と同じこと（違えば `conflict`）。

| result | 型 | 内容 |
| --- | --- | --- |
| `plan_id` | string | `macro.apply` に渡す |
| `op` | string | params と同じ |
| `id` | string | 対象のマクロ ID |
| `base_revision` | string? | 照合に使う revision（`create` は無し） |
| `expires_in_ms` | int | 失効までの時間（600000） |
| `before` | string? | 今のファイルの全文（`create` は無し） |
| `after` | string? | 書く全文（`delete` は無し）。**承認ダイアログを出すときは［詳細を見る］で、これをそのまま見せる** |
| `actions` | ActionDetail[] | `after` が `custom` で呼ぶユーザー定義アクション（§4.14 と同じ形。スクリプト全文を含む）。`call_macro` の呼び先（その先も）が呼ぶものも入る |
| `macros`? | CalledMacro[] | `after` が `call_macro` で呼ぶマクロ（間接も含む。重複なし）。無ければ省略。**承認ダイアログは名前と状態を常に見せる** |
| `used_by`? | string[] | `delete` のとき、このマクロを直接呼んでいるマクロ ID。無ければ省略 |

**CalledMacro**: `id` / `name` / `status`（MacroStatus）/ `content`?（`.atmacro` の全文）

エラー: `invalid_params` / `not_found` / `conflict`

### 4.11. `macro.apply`

承認された計画を実行する（ファイルを書く・消す、承認記録を更新する）。成功したら §5.5 を全接続に送る。

| params | 型 | 内容 |
| --- | --- | --- |
| `plan_id` | string | `macro.plan` の result |

| result | 型 | 内容 |
| --- | --- | --- |
| `op` / `id` | string | 実行した計画 |
| `revision` | string? | 書いた後の revision（`delete` は無し） |

エラー: `plan_expired` / `conflict`（plan の後にファイルが変わった。何も書いていない）/ `internal`（書けなかった）

### 4.12. `macro.test`

マクロを今すぐ1回実行する（［テスト実行］）。GUI からは対話的な操作なので、承認の手順は挟まない（ただし実行前のハッシュ照合はする）。

- 実行はデーモンの別スレッドで行い、HID・IPC の処理は止めない。マクロは1つずつ順に実行する（キー送信が混ざらないように）
- **応答は実行が終わってから返る**（`transform_paste` などは数十秒かかることがある）。結果は §5.6 でも全接続に送る

| params | 型 | 内容 |
| --- | --- | --- |
| `id` | string | マクロ ID |

| result | 型 | 内容 |
| --- | --- | --- |
| `id` | string | マクロ ID |
| `duration_ms` | int | かかった時間 |

エラー: `not_found` / `invalid_definition` / `approval_required` / `hash_mismatch` / `unsupported` / `permission_denied` / `execution_failed` / `timeout`（`message` は「何番目のどのアクションで、なぜ」まで。テキストや出力は入れない）

### 4.13. `action.list`

ユーザー定義アクションの一覧。`<config>/actions/*/` を毎回読み直してハッシュを計算する。

params: なし

| result | 型 | 内容 |
| --- | --- | --- |
| `actions` | ActionSummary[] | ID 順 |

**ActionSummary**: `id` / `name`（読めないときは `id`）/ `description`? / `status`（ActionStatus）/ `hash`?（今のディレクトリのハッシュ。読めないときは無し）/ `message`?

### 4.14. `action.get`

| params | 型 | 内容 |
| --- | --- | --- |
| `id` | string | アクション ID |

| result | 型 | 内容 |
| --- | --- | --- |
| `action` | ActionDetail | 下表 |

**ActionDetail**

| キー | 型 | 内容 |
| --- | --- | --- |
| `id` / `name` / `description`? / `status` / `hash`? / `message`? | | ActionSummary と同じ |
| `params` | Param[] | 引数の定義（`invalid` のときは空） |
| `run` | object | `{"linux"?: string, "windows"?: string}`（`invalid` のときは空） |
| `timeout_ms` | int? | |
| `files` | FileEntry[] | ディレクトリ内の全ファイル（相対パス順） |
| `changed_files` | FileChange[] | 承認時から変わったファイル（`modified` のときだけ中身がある） |
| `dir`? | string | アクションのディレクトリの絶対パス（GUI の［フォルダを開く］用。2026-12-22 追加。デーモンは常に入れる） |

**FileEntry**: `path`（`/` 区切りの相対パス）/ `size`（バイト）/ `content`?（UTF-8 として読めて 256 KiB 以下なら全文。それ以外は無し）

**FileChange**: `path` / `change`（`added` / `removed` / `modified`）

エラー: `not_found`

### 4.15. `action.plan`

ユーザー定義アクションの承認（登録・再承認）・削除の計画を立てる（**書かない**）。

| params | 型 | 内容 |
| --- | --- | --- |
| `op` | string | `approve`（今のディレクトリの内容を承認する。登録と再承認を兼ねる）/ `remove`（ディレクトリと承認記録を消す） |
| `id` | string | アクション ID |

検証: ディレクトリがあること（無ければ `not_found`）、`approve` は ActionFile が正しいこと（だめなら `invalid_definition`）。

| result | 型 | 内容 |
| --- | --- | --- |
| `plan_id` | string | `action.apply` に渡す |
| `op` / `id` | string | params と同じ |
| `hash` | string | plan のときのディレクトリのハッシュ（apply の直前に照合する） |
| `expires_in_ms` | int | 600000 |
| `action` | ActionDetail | 承認ダイアログに出す全文（ActionFile とスクリプト） |
| `used_by` | string[] | このアクションを呼んでいるマクロ ID（`remove` の注意書き用） |

エラー: `not_found` / `invalid_definition`

### 4.16. `action.apply`

| params | 型 | 内容 |
| --- | --- | --- |
| `plan_id` | string | `action.plan` の result |

| result | 型 | 内容 |
| --- | --- | --- |
| `op` / `id` | string | 実行した計画 |
| `status` | string | 実行後の ActionStatus（`approve` は `approved`、`remove` は `removed`） |

成功したら §5.7 を全接続に送る。

エラー: `plan_expired` / `conflict`（plan の後にファイルが変わった。何もしていない）/ `internal`

### キーマップの適用済みの履歴の共通事項（§4.17〜§4.21）

上位仕様 7.3.2「変更履歴と Undo / Redo」。**履歴はデーモンが持つ**（GUI・CLI・トレイのどこから戻しても同じ履歴を辿るため）。今記録するのはキーマップ（`target: "keymap"`）だけ。

**保存場所**: `<config>/history.json`（デーモンだけが書く。`0600`、一時ファイルに書いてから置き換える）。

```jsonc
{
  "format": 1,
  "keyboards": {
    "1122334455667788": {          // キーボード UID（§4.4 の keyboard_uid）
      "cursor": 2,                 // 現在地（下の「現在地」）
      "next_id": 3,                // 次に振る id
      "entries": [ HistoryEntry, … ] // 古い順。最大 50 件
    }
  }
}
```

- **キーボード UID ごとに別の履歴**（別のキーボードの状態へ戻らないように）。要求は**今繋がっているキーボード**の履歴を対象にする。
- 読めない・`format` が `1` 以外のファイルは、`history.json.broken` に名前を変えて退避し（次の保存で上書きしないため）、空の履歴から始める。
- 1件 ＝ 人が1回操作した単位（`keymap.apply` 1回、`keymap.set_key` 1回、外部変更の取り込み1回）。**直近 50 件**を残し、超えたら古い順に捨てる。
- `id` はキーボードごとに 1 から振り、捨てても再利用しない。

**現在地（cursor）**: int。「実機が今この位置の状態のはず」という位置。

| 値 | 意味 | その位置の状態 |
| --- | --- | --- |
| `0` | 一番古い項目より前 | 一番古い項目の `before` |
| 項目の `id` | その項目を適用した後 | その項目の `after` |

- 履歴は1本の線。現在地より後ろの項目が **Redo 側**。現在地が末尾でないときに新しい1件を足すと、Redo 側は捨てる。
- 現在地を動かすのは **書き込みが成功したとき**（新しい1件・goto）と外部変更の取り込みだけ。§4.19〜§4.21 は**書き込まない**ので現在地を動かさない。

**記録の規則**

1. `keymap.apply` / `keymap.set_key` で1キー以上書けたら、書き終えた後に全体を読み直して `after` にし、`before` は `after` の書いたキーを書く前の値に戻したもの（書き込みは1スレッドで順に行うので、その間に他のキーは変わらない）
2. `before` が現在地の状態と違えば、**先に外部変更の1件**（`before` = 現在地の状態、`after` = 書く前の実機）を足してから、適用の1件を足す
3. `keymap.apply` に `history_goto` があり、`after` がその位置の状態とちょうど同じなら、足さずに現在地をその位置へ動かす（goto）
4. どれでも §5.8 を送る

**外部変更の取り込み**: 次の時点で実機を全部読み、現在地の状態と違えば `source: "external"` の1件を足す（Redo 側は捨てる）。

- デーモンの起動時・キーボードが繋がったとき（挿し直し・通信エラーからの復帰を含む）
- Vialモードを抜けたとき（Vialモードの切り替えはトレイと一緒に実装する。今は未配線）
- §4.19〜§4.21 の照合のとき
- **履歴が空なら何も足さない**（`before` にできる「前の状態」が無いため。最初の適用で `before` に実機の状態が入る）
- 記録してある状態とレイヤー数・行数・列数が違う（同じ UID でファームを焼き直した）ときは、そのキーボードの履歴を捨てて空から始める（違う形の状態へは戻せないため）

**HistoryEntry**（`history.json` と §4.18 の形）

| キー | 型 | 内容 |
| --- | --- | --- |
| `id` | int | キーボードごとの通し番号 |
| `at` | string | 記録した時刻（RFC 3339、UTC。例 `2026-12-19T12:04:12Z`） |
| `source` | string | `gui` / `cli` / `agent` / `external` / `trial`。`gui` / `cli` / `agent` は呼び出し元の申告で決まる（§4.1・§4.22）。`trial` は試し打ちの復帰（§4.38） |
| `target` | string | `keymap`（将来 `profile` / `macro` / `action` / `oled`）。`before` / `after` の形は `target` で決まる |
| `summary` | string | 人が読む要約（デーモンが作る。キーコードは 16 進。GUI は `changes` から自分で作ってよい） |
| `before` / `after` | KeymapState | `target: "keymap"` のとき。変更前・変更後のキーマップ全体（全レイヤー） |
| `approval` | string? | 承認を経た書き込みなら承認 ID（今は常に無し） |

**KeymapState**: `layers` / `rows` / `cols`（int）/ `keymap`（int[][][]。§4.5 と同じ `keymap[layer][row][col]`）

**HistorySummary**（§4.17 の一覧・§4.19〜§4.21 の項目。`before` / `after` の代わりに変わったキーを持つ）

| キー | 型 | 内容 |
| --- | --- | --- |
| `id` / `at` / `source` / `target` / `summary` / `approval`? | | HistoryEntry と同じ |
| `changed_count` | int | 変わったキーの数 |
| `changes` | KeyDiff[] | 変わったキー（layer → row → col の順。**先頭 8 件まで**。全部は §4.18 で取る） |

**KeyDiff**: `layer` / `row` / `col` / `before` / `after`（int）

### 4.17. `history.list`

今繋がっているキーボードの履歴の一覧と現在地。

params: なし

| result | 型 | 内容 |
| --- | --- | --- |
| `keyboard_uid` | string | 対象のキーボード UID |
| `cursor` | int | 現在地 |
| `entries` | HistorySummary[] | **古い順**（GUI の履歴パネルはこの順のまま上から並べ、現在地の下に Redo 側を出す） |

エラー: `not_connected` / `internal`（履歴を使えない）

### 4.18. `history.get`

| params | 型 | 内容 |
| --- | --- | --- |
| `id` | int | 項目の id |

| result | 型 | 内容 |
| --- | --- | --- |
| `entry` | HistoryEntry | `before` / `after` を含む全体 |

エラー: `not_connected` / `not_found`

### 4.19. `history.undo` / 4.20. `history.redo` / 4.21. `history.goto`

GUI 向けの Undo / Redo / goto。**デーモンは書き込まない**。開くべき状態を返し、GUI はそれを下書きとして開いて［適用］（§4.7、`history_goto` 付き）で書く（上位仕様 7.3.2「GUI からの場合は、照合までは同じで、『before を書き込む』が下書きを開く操作に置き換わる」）。

> CLI・トレイ用の「デーモンがその場で書く Undo」は後で別の要求として足す（照合と状態の計算は共通にしてある）。

デーモンの手順:

1. Vialモード中なら `vial_mode_active`、繋がっていなければ `not_connected`
2. 実機を全部読み、現在地の状態と照合する。違えば**先に外部変更の1件を足し**（§5.8 も送る）、現在地をそこへ動かしてから続ける
3. 行き先を決める

| 要求 | params | 行き先 |
| --- | --- | --- |
| `history.undo` | なし | 現在地の1つ前（現在地の項目の `before`）。現在地が `0` なら `not_found` |
| `history.redo` | なし | 現在地の1つ後（次の項目の `after`）。Redo 側が無ければ `not_found` |
| `history.goto` | `id`: int | その位置（`0` = 一番古い項目より前）。無い id なら `not_found`（手順 2 で Redo 側が捨てられた場合も） |

| result | 型 | 内容 |
| --- | --- | --- |
| `cursor` | int | 行き先の位置。［適用］の `history_goto` にそのまま渡す |
| `keymap` | KeymapState | 行き先の状態（全体）。GUI は今の実機との差を下書きにする |
| `entry` | HistorySummary? | 戻す / やり直す項目（undo は現在地の項目、redo は次の項目、goto は行き先の項目。行き先が `0` の goto は無し） |
| `external` | HistorySummary? | 手順 2 で外部変更を記録したときだけ。GUI は `keymap.get` で読み直してから下書きを作ること |

エラー: `not_connected` / `vial_mode_active` / `device_error` / `not_found` / `internal`

### CLI・AI エージェント連携の共通事項（§4.22〜§4.27）

上位仕様 7.7。CLI `atelier`（`daemon/crates/atelier-cli`）は HID に触らない、GUI と同じ IPC の**薄いクライアント**。ガードレールは**デーモン側の1枚**（CLI が省いても、IPC を直接叩いても同じ検査が掛かる）。

- **呼び出し元**は §4.1 の申告で決まる。**承認・却下（§4.24・§4.25）は `gui` からだけ**できる（CLI からは `permission_denied`。エージェントが自分で承認する道を作らない）。
- **CLI からのマクロの書き込みと実行**は §4.35〜§4.37 の承認を経る口だけを使う（2026-12-24 変更）。`macro.apply` は CLI からは常に `permission_denied`、`macro.test` は非対話からは `permission_denied`。**ユーザー定義アクションの書き込みと `.atpack` の取り込み**（`action.plan` / `action.apply` / `action.create` / `bundle.import`）は未対応で、CLI からは `permission_denied`（読み取りの `*.list` / `*.get` は通る）。
- **監査ログ**（G8）: 全ての書き込み（GUI・CLI・エージェント）と、止めた・却下した・期限切れの試みを `<config>/audit.jsonl`（JSON Lines、`0600`、追記。5 MiB を超えたら `audit.jsonl.1` に回して新しく始める）に1行ずつ残す。形は §4.27 の AuditEntry。**打鍵の中身・マクロの入力テキストは入れない**（G9）。
- **履歴との関係**（G6）: 自動スナップショットは §4.17 の履歴と同じもの。CLI・エージェントの書き込みは `source: "cli"` / `"agent"` で記録され、承認を経たものは `approval` に承認 ID が入る。

### 4.22. ガードレール（`keymap.apply` の検査）

`keymap.apply` が CLI から呼ばれたとき、デーモンは書く前に次を検査して `GuardReport`（result の `guard`。`dry_run` でも同じ）を作る。**書き込み後のキーマップ**（今の実機に `changes` を重ねたもの）で判定する。

| # | 検査 | 内容 | 対話的な CLI | 非対話 |
| --- | --- | --- | --- | --- |
| G1 | 差分書き込み | 値が変わるキーだけ書く（`keymap.apply` が既にそう） | ✅ | ✅ |
| G2 | revision 照合 | `base_revision` が今の実機と違えば `conflict`（`revision_mismatch`） | ✅ | ✅ |
| G3 | 脱出経路 | (a) レイヤー0 の英字 26・Enter・Esc・Backspace、(b) どのレイヤーからもレイヤー0 へ戻れる（常駐的に入れるレイヤー〔`TO` / `TG` / `DF` / `TT`〕に `TO(0)` / `DF(0)` / 自分自身の `TG` / `TT` がある）。**書く前は満たしていたものが書いた後に満たさなくなったとき**だけ咎める（最初から英字の無いマクロパッドなどを止めないため） | 警告 | **拒否** |
| G4 | 禁止キーコード | `QK_BOOT` / `QK_REBOOT` / `QK_CLEAR_EEPROM`（v6 は `0x7C00` / `0x7C01` / `0x7C03`。v5 は `0x5C00` からの同じ並びで置いた〔v5 の番号は実機で未確認〕）。**`QK_BOOT` は GUI と同じく全員拒否**（上位仕様の「対話的は警告のみ」より厳しいが、GUI の既存の拒否と揃えた） | `QK_BOOT` は拒否、他は警告 | **拒否** |
| G5 | 変更件数の上限 | 値が変わるキーが **24 個**を超えたら拒否 | — | **拒否** |

`GuardReport`

| キー | 型 | 内容 |
| --- | --- | --- |
| `findings` | Finding[] | 見つかった問題（無ければ空） |
| `blocked` | bool | 止める検査（`blocking: true`）が1件でもあるか |
| `approval_required` | bool | この呼び出し元だと、書く前にデスクトップでの承認が要るか（非対話なら `true`） |
| `changed_count` | int | 値が変わるキーの数 |
| `max_changes` | int | G5 の上限（24） |

`Finding`: `guard`（`G3` / `G4` / `G5`）/ `code`（`escape_keys_missing` / `no_way_back` / `forbidden_keycode` / `too_many_changes`）/ `message`（直し方つき）/ `blocking`（この呼び出し元で止めるか）

- `dry_run` のときは、`blocked: true` でもエラーにせず `GuardReport` を返す（エージェントは**承認を待つ前に案を直せる**）。
- `dry_run` でないとき `blocked: true` なら `guardrail_blocked`（`data.findings`）で、何も書かず・承認待ちにも入れず・通知も出さない（監査ログには `blocked` で残す）。
- 非対話で `blocked: false` かつ値が変わるキーがあれば**承認待ちに入る**（§4.23）。値が変わらなければ承認は要らず、そのまま `written: false` で返す。

### 4.23. `approval.list`

デーモンが持っている承認待ち（上位仕様 7.7.5.4 の `pending`）の一覧。**承認待ちはデーモンのメモリだけにあり**、デーモンが落ちたら消える（待っていた CLI の接続も切れるため）。

params: なし

| result | 型 | 内容 |
| --- | --- | --- |
| `pending` | Pending[] | 古い順 |

**Pending**（§5.9 `approval.created` の data も同じ）

| キー | 型 | 内容 |
| --- | --- | --- |
| `id` | string | 承認 ID（`p1`, `p2` …。デーモンの起動ごとに 1 から） |
| `at` / `expires_at` | string | 登録時刻・期限（RFC 3339、UTC）。期限を過ぎたら却下扱い |
| `expires_in_secs` | int | この応答（イベント）を作った時点の残り秒数 |
| `source` | string | `cli` / `agent`（今は非対話だけが待つので `agent`） |
| `method` | string | 待っている要求（`keymap.apply` / `history.redo_now`） |
| `command` | string | CLI が付けた説明（`keymap apply km.yaml`） |
| `summary` | string | 人が読む要約（「AI がキーマップを 6 キー変更しようとしています」） |
| `keyboard_uid` | string | 対象のキーボード |
| `changed_count` | int | 変わるキーの数 |
| `changes` | KeyDiff[] | 変わるキー（**全部**。配列図に重ねて見せる） |
| `findings` | Finding[] | ガードレールの警告（拒否のものは承認待ちに入らないので、通常は警告だけ） |
| `macro`? | MacroReview | マクロの承認待ちのときだけ（§4.35。2026-12-24 追加） |

**承認待ちの流れ**: 非対話の書き込みが来る → デーモンが検査して承認待ちに入れる → §5.9 を全接続に送り、`notify-send`（Linux）でデスクトップ通知を出す → **GUI が §4.24 / §4.25 で答える**か、**期限（既定 120 秒。GUI が閉じていれば開かれるまで待つ）が過ぎる**まで、**待っている CLI の要求は応答を保留する** → 結末のとき同じ `id` で応答する（承認 = 書き込みの結果、却下 = `approval_rejected`、期限切れ = `approval_timeout`）→ §5.10 を送る。待っていた CLI の接続が切れたら承認待ちは捨てる（`outcome: "failed"`）。`no_wait` の要求は別（§4.41）。

承認のとき、デーモンは**書く直前にもう一度**全部検査・照合する（`expected`・`base_revision`・ガードレール）。承認待ちの間に実機が変わっていたら、書かずに待っていた CLI へ `conflict` を返し、§4.24 の結末は `failed`。

### 4.24. `approval.approve` / 4.25. `approval.reject`

| params | 型 | 内容 |
| --- | --- | --- |
| `id` | string | 承認 ID |

| result | 型 | 内容 |
| --- | --- | --- |
| `id` | string | 承認 ID |
| `outcome` | string | `approved`（書けた）/ `rejected` / `expired` / `failed`（承認したが書けなかった・呼び出し元が切れていた）|
| `message` | string? | `failed` の理由 |

エラー: `permission_denied`（`gui` 以外から）/ `not_found`（未知・期限切れ・処理済み）

### 4.26. `history.undo_now` / `history.redo_now`

CLI・トレイ用の「デーモンがその場で書く」Undo / Redo（§4.19・§4.20 の GUI 向けは書かない）。手順は §4.19・§4.20 と同じ（実機との照合 → 行き先を決める）の後、**行き先の状態との差を実機に書く**（`keymap.apply` と同じ読み直し・照合つき）。書けたら現在地をその位置へ動かす（新しい1件は足さない。Redo 側が残る）。

| params | 型 | 内容 |
| --- | --- | --- |
| `command` | string? | CLI の説明（承認ダイアログ・監査ログ用） |
| `wait_secs` | int? | 承認待ちの上限秒数（`history.redo_now` が非対話のときだけ） |
| `no_wait` | bool? | §4.41（`history.redo_now` が非対話のときだけ効く）。2026-12-28 追加 |

| 呼び出し元 | `history.undo_now` | `history.redo_now` |
| --- | --- | --- |
| GUI・対話的な CLI | その場で書く | その場で書く |
| 非対話 | **承認なしでその場で書く**（上位仕様 7.7.5.4「undo は不要。エージェントが自分の失敗に気づいたとき即座に戻せることに価値がある」） | **承認待ち**（§4.23。`approval.list` に出る） |

ガードレール G3〜G5 は掛けない（戻す先は過去に実機にあった状態。Redo は人が承認する）。`QK_BOOT` が行き先にあれば書かず `forbidden_keycode`。

| result | 型 | 内容 |
| --- | --- | --- |
| `cursor` | int | 書いた後の現在地 |
| `changes` | Applied[] | 書いたキー（§4.7 と同じ形。状態が同じなら空） |
| `approval_id` | string? | 承認を経たときの承認 ID |

エラー: `not_connected` / `vial_mode_active` / `device_error` / `not_found`（戻す・やり直す項目が無い）/ `conflict` / `verify_failed` / `forbidden_keycode` / `approval_rejected` / `approval_timeout` / `internal`

### 4.27. `audit.list`

監査ログ（`audit.jsonl`）を読む。CLI の `log` と GUI の設定画面が使う。

| params | 型 | 内容 |
| --- | --- | --- |
| `limit` | int? | 新しい方から数えた件数（既定 100、1〜1000） |
| `since` | string? | この時刻（RFC 3339、UTC）以降だけ |

| result | 型 | 内容 |
| --- | --- | --- |
| `entries` | AuditEntry[] | **古い順**。読めない行は飛ばす |

**AuditEntry**（`audit.jsonl` の1行と同じ）

| キー | 型 | 内容 |
| --- | --- | --- |
| `at` | string | 時刻（RFC 3339、UTC） |
| `caller` | string | 出どころ `gui` / `cli` / `agent` |
| `command` | string | CLI の説明（`keymap apply km.yaml`）。無ければ要求名（`keymap.apply` / `keymap.set_key` / `history.undo_now` / `macro.apply` …） |
| `summary` | string | 人が読む要約（キーマップは `L0 R1C0: 0x00E0 → 0x002C` / `3 キー（L0）`、マクロは `id: <ID>`。中身は入れない） |
| `result` | string | `ok` / `rejected`（承認で却下）/ `blocked`（ガードレール）/ `failed` / `expired`（承認待ちの期限切れ） |
| `approval` | string | `not_required` / `approved` / `rejected` / `expired` |
| `approval_id` | string? | 承認 ID |
| `history_id` | int? | 書いた結果の履歴の項目（G6） |
| `error_code` | string? | 失敗・拒否のときのコード（§6） |
| `keyboard_uid` | string? | 対象のキーボード |
| `changed_count` | int | 変わったキーの数 |
| `changes` | KeyDiff[] | 変わったキー（先頭 64 件まで） |

### インポート・エクスポートの共通事項（§4.28〜§4.30。2026-12-22 追加）

マクロとユーザー定義アクションを `.atpack`（独自拡張子の JSON 1 ファイル）で持ち出し・取り込みする。**ファイルの読み書きは GUI がする**。デーモンとは `.atpack` の**中身（JSON）**でやり取りし、**ファイルパスは受け取らない**（デーモンに任意のパスを読み書きさせないため）。

**`.atpack`**（`pack`）

```json
{
  "format": 1,
  "macros": [
    {"id": "obs-live", "name": "配信を始める", "actions": [{"type": "custom", "action": "obs-scene", "params": {"scene": "配信"}}]}
  ],
  "actions": [
    {"id": "obs-scene", "files": [
      {"path": "action.atact", "content_base64": "eyJmb3JtYXQiOjEs…"},
      {"path": "run.sh", "content_base64": "b2JzLWNtZCBzY2VuZS…"}
    ]}
  ]
}
```

| キー | 型 | 内容 |
| --- | --- | --- |
| `format` | int | `1`（知らない値は `invalid_params`） |
| `macros` | Macro[] | `{id, name, actions}`（§4.9 と同じ。`format` は付けない）。無ければ空 |
| `actions` | PackAction[] | `{id, files}`。`files` は `{path, content_base64}`（`path` は `/` 区切りの相対パス、中身は標準の base64・`=` 詰め）。アクションのディレクトリの全ファイル（`action.atact` を含む）。無ければ空 |

- **承認記録（`approvals.json` の中身）は入れない**。取り込んだものは必ず未承認になる。
- **中身の注意**: マクロのコマンド・定型文・スクリプトなどが**そのまま入る**。共有する前に、パスワード・トークンなどが入っていないか確かめること（GUI は書き出すときに短く知らせる）。
- **検証**（`bundle.inspect` / `bundle.import` が同じ検査をし、不正なら `invalid_params` で**どこが悪いか**を返して何も書かない）: `format` / マクロは `.atmacro` と同じスキーマと ID の規則（§4 共通事項）/ アクションは ID の規則・`action.atact` が入っていて ActionFile のスキーマに合う / `path` は相対パスのみ（空・`.`・`..`・絶対パス・`\`・`:` は不可、1 区切り 200 バイトまで）・重複不可・ファイルとディレクトリが同じ名前になる並びは不可 / ファイル数 256 個まで・中身の合計 16 MiB まで（アクション1個あたり。`action.get` の読み取り上限と同じ）/ マクロ・アクションは各 100 個まで / **`.atpack` 全体は JSON にして 32 MiB まで** / マクロが `custom` で呼ぶアクションは**同じ `.atpack` に入っていること**（引数も定義に合うこと）/ `call_macro` の呼び先も**同じ `.atpack` に入っていて**、循環が無く、深さが 8 マクロ以内であること。
- **IPC の 1 行の上限**: 認証前は 1 MiB のまま、認証後（`hello` 済み）は 40 MiB（`.atpack` を 1 行で運べるように。2026-12-22）。

### 4.28. `bundle.export`

保存済みのマクロ・ユーザー定義アクションから `.atpack` の中身を作る（**書かない**。GUI が受け取った JSON をファイルに書く）。マクロを書き出すと、`call_macro` の呼び先（その先も）と、それらの `custom` が呼ぶアクションも一緒に入る。

| params | 型 | 内容 |
| --- | --- | --- |
| `kind` | string | `macro` / `action` |
| `id` | string | マクロ ID / アクション ID |

| result | 型 | 内容 |
| --- | --- | --- |
| `pack` | Pack | 上の `.atpack` の中身（`kind: "macro"` は `macros` の先頭に指定のマクロ・続けて呼び先のマクロ＋呼び先の `actions`、`kind: "action"` は `actions` に1個） |

承認状態は問わない（未承認・`modified` でも、今のファイルをそのまま入れる）。GUI は保存前の編集中の内容ではなく、保存済みのファイルが書き出されることを伝える。

エラー: `not_found` / `invalid_definition`（読めないマクロ・アクション、呼び先が無い・読めない、シンボリックリンクを含む等）/ `invalid_params`（`kind` が不正）。書き出す内容が上の 32 MiB を超えるときは `invalid_definition`。

### 4.29. `bundle.inspect`

`.atpack` を検証して、取り込む前の確認画面に出す内容と ID の重なりを返す（**何も書かない**）。

| params | 型 | 内容 |
| --- | --- | --- |
| `pack` | object | 読み込んだ `.atpack` の中身そのまま（検証はデーモンがする） |

| result | 型 | 内容 |
| --- | --- | --- |
| `macros` | PackMacroInfo[] | `.atpack` の順 |
| `actions` | PackActionInfo[] | `.atpack` の順 |

**PackMacroInfo**: `id` / `name` / `action_count`（int）/ `uses`（string[]。`custom` で呼ぶアクション ID）/ `calls`?（string[]。`call_macro` で直接呼ぶマクロ ID。無ければ省略）/ `exists`（bool。同じ ID のマクロが既にある）

**PackActionInfo**: `id` / `name` / `description`? / `files`（`{path, size}` の配列。`.atpack` の順）/ `exists`（bool。同じ ID のアクションが既にある）

エラー: `invalid_params`（上の検証に通らない。`message` に場所と理由）

### 4.30. `bundle.import`

`.atpack` の項目を取り込む。**すべて未承認**で追加する。マクロは保存時の承認ダイアログ、アクションは §4.15 の承認を通るまで実行されない（実行前の照合は `approval_required`）。

| params | 型 | 内容 |
| --- | --- | --- |
| `pack` | object | `.atpack` の中身（§4.29 と同じ） |
| `resolutions` | Resolution[]? | ID が重なる項目の扱い。`{kind, id, resolution}`（`kind` は `macro` / `action`、`id` は `.atpack` の中の ID、`resolution` は下表）。**書かれていない項目は `skip`**。`.atpack` に無い項目を指すと `invalid_params`。ID が重ならない項目には効かず、常にそのまま追加する |

| `resolution` | 動き |
| --- | --- |
| `skip` | 取り込まない（既存のまま。既定） |
| `rename` | 別の ID で追加する。`<id>-2`、`<id>-3` … のうち、既存にも `.atpack` の中にも無い最初のもの（64 文字を超えるときは元の ID を縮める）。**アクションを別 ID で追加したら、取り込むマクロの `custom.action` を新しい ID に書き換える**。マクロの `id` も新しい ID になり、**取り込むマクロの `call_macro.macro` も新しい ID に書き換える** |
| `overwrite` | 既存を上書きする。アクションはディレクトリごと入れ替わり（`.atpack` に無い古いファイルは残らない）、**承認記録（`approvals.json` の該当エントリ）は消える**＝上書きしたものも未承認になる |

- **承認記録は常に消す**: 書いた ID に承認記録が残っていても（ファイルだけ消された等）消す。取り込んだものが承認済みになることは無い。
- **スキップしたアクションを呼ぶマクロ**を取り込むときは、既にあるそのアクションの引数の定義にマクロの `params` が合うことも確かめる（合わなければ `invalid_params`。何も書かない）。
- **スキップしたマクロを呼ぶマクロ**を取り込むときは、既にあるマクロを呼ぶことになる。取り込んだ後の状態で循環・深さ超過・読めない呼び先が出るなら `invalid_params`（何も書かない）。
- **書き方**: 先に全部を検証し（不正なら何も書かない）、アクションは一時ディレクトリに全ファイルを書いてから差し替える。途中で書けなくなったら、書いたものを元に戻して `internal` を返す。成功したら §5.5 `macro.changed`（`created` / `updated`）・§5.7 `action.changed`（`status: "unapproved"`）を項目ごとに全接続へ送る。
- **CLI からは使えない**（`permission_denied`）。監査ログ（§4.27）に `bundle.import` として残る。

| result | 型 | 内容 |
| --- | --- | --- |
| `macros` | ImportedItem[] | `.atpack` の順 |
| `actions` | ImportedItem[] | `.atpack` の順 |

**ImportedItem**: `id`（`.atpack` の中の ID）/ `outcome`（`added` / `renamed` / `overwritten` / `skipped`）/ `new_id`?（`renamed` のとき、実際に付けた ID）

エラー: `invalid_params`（検証に通らない・スキップしたアクションと引数が合わない）/ `internal`（書けなかった。書いたものは戻してある）

### 4.31. `action.create`

ユーザー定義アクションの**ひな形**を作る（2026-12-22 追加）。アプリ内でスクリプトや引数を編集する口は無く、作ったあとは人がファイルマネージャー・エディタで編集して、§4.15 で承認する。

| params | 型 | 内容 |
| --- | --- | --- |
| `id` | string | アクション ID（§4 共通事項の規則。だめなら `invalid_params`） |
| `name` | string | 表示名（前後の空白は落とす。1〜100 文字。だめなら `invalid_params`） |
| `description` | string? | 説明（前後の空白を落として空なら書かない） |

`<config>/actions/<id>/` に次の 2 ファイルを書く（`action.atact` は `run.sh` とともに ActionFile として valid）。

- `action.atact`: `format` / `name` / `description`? / `params`（例の引数 `message`: `string`・`required`）/ `run: {"linux": "run.sh"}`
- `run.sh`: 例の引数を環境変数 `ATELIER_ARG_MESSAGE` で受けて `notify-send` で通知するスクリプト。引数は環境変数で渡ること・シェルの文字列に埋め込まずダブルクォートで使うこと・ファイルを変えたら再承認が必要なことを日本語のコメントで説明する

- **未承認で作る**: 承認記録は作らない。同じ ID の古い承認記録が `approvals.json` に残っていれば消す。承認して使うには §4.15 の plan → apply を通る
- ディレクトリ（またはリンク）が既にあれば、何も書かずに `conflict`
- ファイルは `write_atomic`（一時ファイル → rename）で書く。途中で書けなければ作ったディレクトリを消して `internal`
- 成功したら §5.7 `action.changed`（`status: "unapproved"`）を全接続に送る
- **CLI からは使えない**（`permission_denied`）。監査ログ（§4.27）に `action.create` として残る

| result | 型 | 内容 |
| --- | --- | --- |
| `id` | string | params と同じ |
| `status` | string | 常に `unapproved` |
| `dir` | string | 作ったディレクトリの絶対パス |

エラー: `invalid_params` / `conflict` / `internal`

### アプリ別音量の共通事項（§4.32〜§4.34。2026-12-24 追加）

再生中のアプリの一覧と、アプリごとの音量・ミュート。Linux は `pactl`（PipeWire の PulseAudio 互換）、Windows は Core Audio のオーディオセッションを使う（2026-12-25 追加）。操作はデーモンの音声用スレッドで順に実行し（`pactl` は1回 3 秒でタイムアウト）、キーボード（HID）の処理は待たせない。そのため、ほかの要求より後に応答が返ることがある。

**AudioApp**

| キー | 型 | 内容 |
| --- | --- | --- |
| `id` | string | OS に依存しない論理名。`application.process.binary`、無ければ `application.name` を、前後の空白と末尾の `.exe` を除いて小文字にしたもの。どちらも無い再生は `#<sink-input の番号>`（再生が終われば使えない） |
| `name` | string | 表示名。`application.name`、無ければ `application.process.binary`、どちらも無ければ `media.name` |
| `volume` | int | 音量の %。100 を超えることがある（ほかのアプリで上げた値はそのまま返し、勝手に下げない） |
| `muted` | bool | ミュート中か |
| `streams` | int | まとめた再生（sink-input）の数 |

同じ `id` の再生は1つにまとめる。値が揃っていないときの代表値:

- `volume`: 全再生の全チャンネルのうち**最大**の値（PulseAudio のミキサーと同じく、一番大きい音を基準にする）
- `muted`: **全部**がミュートのときだけ `true`（1つでも鳴っていれば `false`）
- `name`: sink-input の番号が一番小さい再生のもの

一覧は `id` の順。

**Windows の対応**（上の sink-input をオーディオセッションに読み替える）: 有効な出力デバイスすべてのセッション（終了したものを除く。停止中のものは含む）が対象。`id` は実行ファイル名から作る（読めないプロセスは表示名、それも無ければ `#<番号>`）。`name` はセッションの表示名、無ければ拡張子を除いた実行ファイル名。システム音は鳴っている間だけ `id: "system_sounds"`・`name: "システム音"` で出る。`volume` は 100 が上限。外部での変化は、接続があるクライアントが1つ以上ある間だけ 1 秒ごとに確かめて §5.11 を送る（接続が無い間は定期的に起きない。接続が来たら1回読み直す）。

**AudioState**

| キー | 型 | 内容 |
| --- | --- | --- |
| `apps` | AudioApp[] | 再生中のアプリ（無ければ `[]`） |
| `error` | エラーオブジェクト? | §5.11 だけで付く。一覧を読めなかった理由（そのとき `apps` は `[]`） |

### 4.32. `audio.list`

params: なし。どの呼び出し元からも使える。result は AudioState（`error` は付かない。読めないときは応答がエラーになる）。

エラー: `unsupported`（この OS では未対応・`pactl` が見つからない）/ `execution_failed`（`pactl` または Core Audio の操作が失敗した）/ `timeout`

### 4.33. `audio.set_volume`

アプリの全再生の、全チャンネルを同じ値にする（左右のバランスは揃う）。ミュートは変えない。**GUI だけ**が使える。

| params | 型 | 内容 |
| --- | --- | --- |
| `id` | string | AudioApp の `id` |
| `volume` | int | `0`〜`100` の整数 |

result は書いた後の AudioApp。

エラー: `invalid_params`（範囲外・整数でない）/ `permission_denied`（CLI・エージェント。何も変えない）/ `not_found`（その `id` の再生が無い）/ §4.32 のエラー（途中で失敗したときは、一部の再生だけ変わっていることがある）

### 4.34. `audio.set_mute`

アプリの全再生のミュートを変える。**GUI だけ**が使える。

| params | 型 | 内容 |
| --- | --- | --- |
| `id` | string | AudioApp の `id` |
| `muted` | bool | ミュートするか |

result は書いた後の AudioApp。エラーは §4.33 と同じ（`volume` の範囲を除く）。

### 承認を待つマクロの要求（§4.35〜§4.37。2026-12-24 追加）

上位仕様 7.7.5.4「マクロの追加・変更は対話的でも常に承認必須」。CLI `atelier macro apply` / `delete` / `test` が使う。承認待ちは §4.23 の同じキューに入り、期限・却下（§4.25）・期限切れ・呼び出し元の切断の扱いはキーマップと同じ。

| 呼び出し元 | 保存・削除 | テスト実行 |
| --- | --- | --- |
| GUI | §4.11 `macro.apply`（今までどおり） | §4.12 `macro.test`（今までどおり） |
| 対話的な CLI | `macro.plan` → `macro.request_apply`（**承認待ち**） | §4.12 `macro.test`（承認済みならそのまま実行） |
| 非対話（エージェント） | 同上（**承認待ち**） | `macro.request_test`（**毎回承認待ち**） |

- CLI からの `macro.apply`（`--yes` 相当の近道は無い）と、非対話からの `macro.test` は `permission_denied`。IPC を直接叩いても同じ。
- 承認できるのは `gui` の `approval.approve_macro` だけ。`approval.approve` はマクロの承認待ちには使えない（`invalid_params`。中身を表示できない古い GUI が承認してしまわないため）。
- **承認されるのは表示した内容だけ**: 登録時に `MacroReview`（全文・呼び先・アクションのファイルと状態）を作り、承認の時点で作り直して一字でも違えば、書かず・実行せず `conflict`。テスト実行は、実行スレッドがマクロ・アクションを読むたびに、承認した revision / ハッシュと照合する（実行待ちの間に書き換えて承認し直されても `conflict`）。
- 監査ログとデスクトップ通知には、マクロ ID・名前・成否（エラーコード）だけを入れる。`command` はデーモンが `macro apply <id>` / `macro delete <id>` / `macro test <id>` を作る（呼び出し元の文字列は入れない）。
- `approval.created` の `data.macro` にはマクロの中身が入る。`atelier watch` / `pending list` は `kind` / `id` / `name` だけを出す。

**MacroReview**

| キー | 型 | 内容 |
| --- | --- | --- |
| `kind` | string | `save`（新規・更新）/ `delete` / `test` |
| `id` / `name` | string | 対象のマクロ |
| `before`? | string | 今のファイルの全文（新規は無し。`test` はこれが実行する内容） |
| `after`? | string | 書く全文（`save` だけ） |
| `actions` | ActionDetail[] | 呼ぶユーザー定義アクション（呼び先のマクロが呼ぶものも含む） |
| `macros` | CalledMacro[] | `call_macro` の呼び先（間接も含む） |
| `used_by` | string[] | `delete` のとき、このマクロを呼んでいるマクロ ID |
| `digest` | string | 上の内容の SHA-256（hex）。`approval.approve_macro` に渡す |

マクロの `Pending` は、`method` が `macro.request_apply` / `macro.request_test`、`keyboard_uid` が空文字列、`changed_count` が 0、`changes` と `findings` が空。

### 4.35. `macro.request_apply`

§4.10 の `plan_id` を承認待ちに入れる（**書かない**）。`plan_id` はこの時点で使用済みになる。**応答は承認・却下・期限切れまで返らない。**

| params | 型 | 内容 |
| --- | --- | --- |
| `plan_id` | string | `macro.plan` の result |
| `wait_secs` | int? | 承認待ちの上限秒数（既定 120、最大 600） |
| `no_wait` | bool? | §4.41。このときは応答がすぐ返る。2026-12-28 追加 |

result は §4.11 と同じ。エラー: `plan_expired` / `conflict` / `approval_rejected` / `approval_timeout` / `internal`

### 4.36. `macro.request_test`

承認済みのマクロの実行を承認待ちに入れる。マクロ・呼び先・アクションのどれかが未承認なら、承認待ちに入れず `approval_required` / `hash_mismatch`。**応答は実行が終わるまで返らない。**

| params | 型 | 内容 |
| --- | --- | --- |
| `id` | string | マクロ ID |
| `wait_secs` | int? | 同上 |
| `no_wait` | bool? | §4.41。このときは応答がすぐ返る。2026-12-28 追加 |

result は §4.12 と同じ。エラー: §4.12 のもの / `conflict` / `approval_rejected` / `approval_timeout`

### 4.37. `approval.approve_macro`

| params | 型 | 内容 |
| --- | --- | --- |
| `id` | string | 承認 ID |
| `digest` | string | 画面に表示した `MacroReview.digest` |

result は §4.24 と同じ（`test` は実行の完了を待たずに `approved`。結果は §5.6）。エラー: `permission_denied`（`gui` 以外）/ `not_found` / `invalid_params`（マクロの承認待ちでない）/ `conflict`（`digest` が違う。承認待ちは残る）

---

### 試し打ちの共通事項（§4.38〜§4.40。2026-12-25 追加）

上位仕様 7.7.5.4「試し打ちモード」。`keymap.apply` に `trial_secs` を付けると、書いた後その秒数だけ試し打ちになる。期限までに `trial.keep`（GUI・トレイの［維持］）が無ければ、デーモンが元に戻す。ガードレール（§4.22）と承認は普通の `keymap.apply` と同じ（非対話なら承認の後に書き、期限は**書いてから**数える）。

- **同時に1件だけ。** 試し打ちの記録があるあいだ、新しい試し打ちは始められない。
- 試し打ち中（期限前、または期限切れで同じキーボードが繋がっている）は、そのキーボードへの `keymap.apply` / `keymap.set_key` / `history.redo_now` と、GUI からの `history.undo` / `history.redo` / `history.goto` は `conflict`。`message` は「試し打ち中です（残り N 秒）。維持するか戻してから、もう一度実行してください」、`data` は `{"trial_active": true, "remaining_secs": N}`。承認待ちの案件が試し打ち中に承認された場合も同じ。
- `history.undo_now`（CLI の `undo`・トレイの［直前の変更を戻す］）は、**試し打ちをすぐ戻して終える**（`trial.revert` と同じ。result は §4.26 の形）。CLI からの `history.undo`（確認の表示用。書かない）は通す。
- **復帰**は、今も試し打ちの値のままのキーだけを元の値に戻す（途中で Vial などが変えたキーは上書きしない）。履歴には `source: "trial"` の新しい1件を足す。［維持］では何も足さない。どちらも監査ログに残る（`trial.keep` / `trial.revert` / `trial.timeout` / `history.undo_now`）。
- **記録**は `<config>/trial.json`（`0600`、一時ファイルに書いてから置き換える）に、**キーボードへ書く前に**保存する。保存できなければ書かない。維持・復帰で消す。
- 期限にそのキーボードが繋がっていなければ、記録を残し（`remaining_secs: 0` = 復帰待ち）、**同じ `keyboard_uid`** のキーボードが繋がったら戻す。別のキーボードには書かない。デーモンの起動時に記録が残っていた場合も同じ。
- 書き込みが途中で失敗したら、書けた分をその場で戻す。戻せなければ（通信が切れたなど）復帰待ちになる。
- Vialモードに入る操作（`vial_mode.set`・トレイ）は、先に試し打ちを戻す。戻せなければ入らずにエラーを返す。ただし復帰待ちで、そのキーボードが繋がっていないときは入れる。

**TrialStatus**

| キー | 型 | 内容 |
| --- | --- | --- |
| `keyboard_uid` | string | どのキーボードの試し打ちか |
| `seconds` | int | 指定された秒数 |
| `remaining_secs` | int | 残り秒数（このメッセージを作った時点。切り上げ）。`0` は復帰待ち |
| `changed_count` | int | 試しているキーの数 |

**TrialEnded**

| キー | 型 | 内容 |
| --- | --- | --- |
| `keyboard_uid` | string | どのキーボードの試し打ちか |
| `changed_count` | int | 試していたキーの数 |
| `skipped_count` | int | 復帰で、外で変えられていたので戻さなかったキーの数（維持では 0） |

### 4.38. `trial.get`

params: なし。result は `{"trial": TrialStatus?}`（試し打ちが無ければ `trial` は付かない）。GUI は接続したときにこれで今の状態を取る。

### 4.39. `trial.keep`

試し打ちを維持して終える。**`gui` からだけ**（CLI は `permission_denied`。エージェントが自分で維持できないように）。params: なし。result は TrialEnded。

エラー: `permission_denied` / `not_found`（試し打ちが無い・期限が切れた）/ `internal`

### 4.40. `trial.revert`

試し打ちを今すぐ戻して終える。params: なし。result は TrialEnded。

エラー: `not_found`（試し打ちが無い）/ `not_connected`（試し打ちをしたキーボードが繋がっていない）/ `vial_mode_active` / `device_error` / `verify_failed` / `conflict`（失敗したら復帰待ちのまま残る）

### 4.41. 承認を待たない要求（`no_wait`。2026-12-28 追加）

`keymap.apply`・`history.redo_now`・`macro.request_apply`・`macro.request_test` は、params に `no_wait: true` を付けられる（CLI の `--no-wait`。`keymap set` は `keymap.apply` を使う）。**承認待ちに入ったときだけ**、応答を保留せずに次の result をすぐ返す（**まだ何も書いていない・実行していない**）。

| result | 型 | 内容 |
| --- | --- | --- |
| `queued` | Queued | `approval_id`（承認 ID）と `expires_in_secs`（期限までの秒数） |

- 通常の成功結果には `queued` というキーが無いので、これの有無で見分ける。
- 承認が要らずその場で終わる場合（GUI・対話的な CLI の書き込み、値が変わらない）や、ガードレールなどで止まる場合は、`no_wait` が無いときと同じ応答。
- `no_wait` の承認待ちは、**呼び出し元の接続が切れても取り消さない**。期限（`wait_secs`。既定 120 秒、上限 600 秒）は同じように効く。承認のときの検査・照合も同じ。結末が出ても元の要求には二度と応答しない（§5.10 は送る）。
- `trial_secs` と併用すると、承認された時点で試し打ちが始まる。
- **古いデーモンは `no_wait` を無視して承認まで待たせる**ので、CLI は先に `approval.status` が通る（知らない ID に `not_found` が返る）ことを確かめる。

### 4.42. `approval.status`（2026-12-28 追加）

承認 ID の今の状態を読む。どの呼び出し元からも使える（読むだけ。承認・却下は §4.24・§4.25 のまま `gui` だけ）。

| params | 型 | 内容 |
| --- | --- | --- |
| `id` | string | 承認 ID |

| result | 型 | 内容 |
| --- | --- | --- |
| `id` | string | 承認 ID |
| `state` | string | `pending` / `approved` / `rejected` / `expired` / `failed`（`pending` 以外は §4.24 の `outcome` と同じ） |
| `message` | string? | `failed` の理由 |
| `expires_in_secs` | int? | `pending` のときだけ。残り秒数 |

- 解決した承認の結果は、`no_wait` かどうかによらず、**デーモンのメモリに直近 50 件だけ**持つ（古いものから捨てる）。承認 ID はデーモンの再起動で `p1` から振り直されるので、**再起動すると結果は失われる**（再起動の前の ID が、後の別の要求を指すこともある）。後から確かめるには §4.27 の監査ログを使う。
- マクロのテスト実行は、承認された時点で `approved`。実行に失敗すると後から `failed` に変わり、`message` にはエラーコードだけが入る。
- マクロの中身（コマンド・入力テキスト）は結果に含めない。

エラー: `not_found`（知らない ID・再起動前の ID・古くて捨てられた ID）

## 5. イベント一覧

### 5.1. `vial_mode.changed`

Vialモードに入った / 抜けたとき。

| data | 型 | 内容 |
| --- | --- | --- |
| `active` | bool | 新しい状態 |

> 抜けたとき（`active: false`）はデーモンがキーマップを読み直している。GUI は表示中のキーマップを取り直すこと。

### 5.2. `diagnostics.changed`

診断結果が変わったとき（キーボードが抜けた / 挿さった、など）。`data` は `diagnostics.get` の `result` と同じ形。

### 5.3. `keyboard.changed`

キーボードが繋がった / 外れた / 状態が変わったとき。`data` は `keyboard.get` の `result` と同じ形。

> GUI は `status` が `connected` になったら `keymap.get` で取り直すこと。

### 5.4. `keymap.changed`

`keymap.set_key` / `keymap.apply` で書き込みが成功したとき（`written: true` のキーだけ。`keymap.apply` は**書いたキー1個ごとに1回**送る）。要求した接続を含む全接続に送る。

| data | 型 | 内容 |
| --- | --- | --- |
| `layer` / `row` / `col` | int | 位置 |
| `keycode` | int | 新しい値 |

### 5.5. `macro.changed`

`macro.apply` / `bundle.import` でマクロを作った・変えた・消したとき。要求した接続を含む全接続に送る。

| data | 型 | 内容 |
| --- | --- | --- |
| `id` | string | マクロ ID |
| `change` | string | `created` / `updated` / `deleted` |
| `revision` | string? | 新しい revision（`deleted` は無し） |

### 5.6. `macro.executed`

マクロを実行し終えたとき（成功・失敗とも。実行前の照合で止めたときも送る）。

| data | 型 | 内容 |
| --- | --- | --- |
| `id` | string | マクロ ID |
| `ok` | bool | 成功したか |
| `error_code` | string? | 失敗したときのコード（§6。`macro.test` のエラーと同じ） |
| `message` | string? | 失敗したときの説明（**テキスト・クリップボード・コマンド出力は入れない**） |

### 5.7. `action.changed`

ユーザー定義アクションの状態が変わったとき（`action.apply` での承認・削除、`bundle.import` での取り込み・`action.create` でのひな形づくり（どちらも `unapproved`）、実行前の照合でハッシュの不一致を見つけたとき）。

| data | 型 | 内容 |
| --- | --- | --- |
| `id` | string | アクション ID |
| `status` | string | ActionStatus（`modified` なら「再承認が必要」） |
| `message` | string? | 説明 |

### 5.8. `history.changed`

キーマップの履歴が変わったとき（項目を足した・現在地が動いた。2026-12-19 追加）。要求した接続を含む全接続に送る。GUI は §4.17 で取り直す。

| data | 型 | 内容 |
| --- | --- | --- |
| `keyboard_uid` | string | どのキーボードの履歴か |
| `cursor` | int | 新しい現在地 |
| `source` | string? | 今回**書いた**項目の出どころ（`gui` / `cli` / `agent`。2026-12-19 追加）。外部変更の取り込みや現在地だけの移動では付かない。`cli` / `agent` のとき GUI は「AI が n 件変更」を出す |
| `entry_id` | int? | 今回の項目（または goto 先）の位置。`source` と一緒に付く |
| `changed_count` | int? | 今回の書き込みで変わったキーの数。`source` と一緒に付く |

### 5.9. `approval.created`

非対話の書き込みが承認待ちに入ったとき（§4.23）。全接続に送る。data は §4.23 の Pending。GUI は**配列図に変わる予定のキーを重ねて表示**し、承認ダイアログを出す。

### 5.10. `approval.resolved`

承認待ちが片付いたとき（承認・却下・期限切れ・呼び出し元が切れた）。全接続に送る。data は §4.24 の result（`id` / `outcome` / `message?`）。GUI は重ね表示を消す。承認で書けたときは、別に §5.4 `keymap.changed` と §5.8 `history.changed`（`source: "agent"`）も届く。

### 5.11. `audio.changed`

再生の開始・終了・音量・ミュートが変わったとき（ほかのアプリからの変更も含む）や、音声サーバーが落ちた / 戻ったとき。全接続に送る。data は AudioState（§4.32 の共通事項）で、**一覧の全体**。読めなくなったときは `apps` が `[]` で `error` が付く。

Linux のデーモンは定期的な問い合わせをせず、`pactl subscribe` で変化を受ける（Windows は接続がある間だけ 1 秒ごとに読み直す。§4.32〜§4.34 の共通事項）。続けて起きた変化は約 150 ms ごとにまとめて1回送る。

### 5.12. `trial.started`

試し打ちが始まったとき。全接続に送る。data は TrialStatus。書き込みが途中で失敗して復帰待ちになったときも、`remaining_secs: 0` で送る。期限が切れても同じキーボードが無いときは追加のイベントは無い（受け手は自分で数えて 0 を復帰待ちとして出す）。

### 5.13. `trial.kept`

維持して終わったとき。全接続に送る。data は TrialEnded。

### 5.14. `trial.reverted`

元に戻して終わったとき（期限切れ・今すぐ戻す・undo・Vialモード・起動後の復帰）。全接続に送る。data は TrialEnded。§5.4 `keymap.changed` と §5.8 `history.changed`（`source: "trial"`）も届く。

---

## 6. エラーコード

エラーオブジェクトは `code`・`message` に加えて、任意で `data`（object）を持てる（2026-12-19 追加）。中身は要求ごとに決める（今は §4.7 だけ）。知らない `data` は無視してよい。

| `code` | 意味 |
| --- | --- |
| `unauthorized` | `hello` 前の要求、またはトークン不一致。デーモンは切断する |
| `version_mismatch` | プロトコルバージョン不一致。デーモンは切断する |
| `unknown_method` | 知らない `method` |
| `invalid_params` | `params` の形が違う |
| `vial_mode_active` | Vialモード中のため実行できない（キーマップの読み書き・履歴など） |
| `not_connected` | キーボードが繋がっていない（見つからない・開けない・Vial 非対応） |
| `device_error` | キーボードとの通信に失敗した（応答なし・抜けた・応答が不正） |
| `conflict` | 書く前に読んだ値が、GUI の思っている値（`expected`）と違った。何も書いていない（`keymap.apply` は1件でも違えば全部書かない）。試し打ち中の書き込みも `conflict`（`data.trial_active`。§4.38） |
| `forbidden_keycode` | 本アプリからは書かせないキーコード（`QK_BOOT`）。何も書いていない |
| `verify_failed` | 書いた後に読み直した値が、書いた値と一致しなかった（`keymap.apply` はそこで止める） |
| `not_found` | 指定した ID のマクロ・ユーザー定義アクション・履歴の項目が無い。`history.undo` / `history.redo` で戻す / やり直す項目が無い（2026-12-19 追加） |
| `invalid_definition` | 保存されているマクロ・アクションのファイルが読めない・スキーマに合わない（2026-12-19 追加） |
| `plan_expired` | `plan_id` が未知・失効・使用済み。plan からやり直す（2026-12-19 追加） |
| `approval_required` | 承認されていないマクロ・アクションを実行しようとした（2026-12-19 追加） |
| `hash_mismatch` | 承認後にファイルが書き換えられている。実行していない。再承認が必要（2026-12-19 追加） |
| `unsupported` | この OS ではまだ使えない機能（Linux・Windows 以外でのマクロ実行など）（2026-12-19 追加） |
| `permission_denied` | OS の権限が無い（Linux で `/dev/uinput` に書けないなど）、または CLI からは許していない操作（承認・却下、マクロ・アクションの書き込み、音量・ミュートの変更）（2026-12-19 追加） |
| `execution_failed` | マクロのアクションが失敗した（終了コード ≠ 0・外部コマンドが無い・選択テキストが無いなど）（2026-12-19 追加） |
| `timeout` | コマンドがタイムアウトした（kill 済み）（2026-12-19 追加） |
| `approval_rejected` | 承認待ちがユーザーに却下された。何も書いていない（2026-12-19 追加。CLI は終了コード 6） |
| `approval_timeout` | 承認待ちが期限内に答えられなかった。何も書いていない（2026-12-19 追加。CLI は終了コード 7） |
| `guardrail_blocked` | ガードレール（G3〜G5。§4.22）に止められた。何も書いていない。`data.findings`（2026-12-19 追加。CLI は終了コード 8） |
| `internal` | デーモン内部のエラー |

---

## 7. TODO（後で足す）

- [x] キーマップ: レイヤー数 / 全体読み出し / 1キー書き込み（§4.5・§4.6）
- [x] キーマップ: 複数キーの［適用］（キーごとの `expected` で照合。§4.7）
- [x] キーマップ: 適用済みの履歴（2026-12-19。上位 7.3.2）: 一覧 / 取得 / GUI 向けの undo・redo・goto（書かずに状態を返す）/ `keymap.apply` の `history_goto`。イベント `history.changed`（§4.17〜§4.21・§5.8）
- [x] キーマップ: 履歴の CLI 向けの即時 Undo / Redo（デーモンが書く。2026-12-19。§4.26）
- [ ] キーマップ: プロファイル・マクロの履歴
- [x] CLI・AI エージェント連携（2026-12-19。上位 7.7）: hello の呼び出し元の申告・ガードレール G2〜G5・承認キュー（G7）・監査ログ（G8）・`approval.*`・`audit.list`（§4.22〜§4.27・§5.9〜§5.10）
- [x] CLI・AI エージェント: `--no-wait` と `pending status`（2026-12-28。§4.41・§4.42）
- [ ] CLI・AI エージェント: ユーザー定義アクション・プロファイルの CLI、承認のトレイメニュー、`atelier stats`、`hello` の `subscribe`
- [ ] キーマップ: リセット / エンコーダ / レイアウトオプションの変更
- [ ] モジュール: 4ベイの装着状態取得、挿抜イベント、入力値のライブイベント（購読制にするか）
- [ ] レイヤー状態イベント（`0xC3` 由来）
- [ ] プロファイル: 一覧 / 取得 / 保存 / 複製 / インポート・エクスポート
- [x] 実行中の音声セッション一覧と、アプリごとの音量・ミュート（2026-12-24。§4.32〜§4.34・§5.11）
- [ ] 音量: フェーダー・プロファイルからの割り当て、Windows の実機確認（2026-12-25 実装）
- [x] マクロ（2026-12-19、旧・コマンド。上位 7.3.3）: 一覧 / 取得 / plan → apply（`base_revision`、plan → apply の2段が常に必要）/ テスト実行。イベント `macro.changed`・`macro.executed`（§4.8〜§4.12・§5.5〜§5.6）
- [x] ユーザー定義アクション（2026-12-19）: 一覧 / 取得（引数定義を含む）/ 承認（登録・再承認）/ 削除（常に承認）。イベント `action.changed`（§4.13〜§4.16・§5.7）
- [x] マクロ・ユーザー定義アクションのインポート・エクスポート（2026-12-22）: `.atpack` の書き出し / 検証つきの確認 / 競合を選べる取り込み（常に未承認）。§4.28〜§4.30
- [x] ユーザー定義アクションのひな形づくり（2026-12-22）: `action.create`（§4.31）、`action.get` の `dir`
- [x] CLI・AI エージェントからのマクロの操作（2026-12-24）: §4.35〜§4.37
- [x] マクロのアクション追加（2026-12-23）: `open_url`・`media`・`call_macro`、`paste_text` の差し込み（`expand`）
- [ ] マクロ: キーボードからの起動（カスタムキーコード → マクロ ID の対応・Raw HID の通知形式。ファーム側が未定）、モジュール操作子への割り当て、Windows の実機確認（2026-12-25 実装）
- [ ] OLED: 設定の取得 / 保存
- [ ] 自動起動の取得 / 設定

---

## 8. fixtures

`fixtures/` の各ファイルは1行1メッセージ。Rust と Dart のテストは**全行を「デコード → エンコード → 再デコード」して同じ値に戻るか**を確かめる。

| ファイル | 中身 |
| --- | --- |
| `requests.jsonl` | §4 の要求の例 |
| `responses.jsonl` | §4 の応答（成功・失敗）の例 |
| `events.jsonl` | §5 のイベントの例 |

> JSON Lines にコメントは書けないので、各行の意味はこの文書の該当節を見ること。
>
> `responses.jsonl` の `id` は `requests.jsonl` の同じ `id` の要求への応答として書く（Rust のテストは `id` から method を引いて result の型を確かめる）。`requests.jsonl` に無い `id` はエラー応答だけに使う。
>
> マクロ・ユーザー定義アクション（§4.8〜§4.16）の例は `id` 100 番台、履歴（§4.17〜§4.21）の例は `id` 200 番台、CLI・AI エージェント連携（§4.22〜§4.27）の例は `id` 300 番台、インポート・エクスポート（§4.28〜§4.30）の例は `id` 400 番台、ひな形づくり（§4.31）の例は `id` 500 番台、アプリ別音量（§4.32〜§4.34）の例は `id` 600 番台、承認を待つマクロ（§4.35〜§4.37）の例は `id` 700 番台、承認を待たない要求（§4.41・§4.42）の例は `id` 800 番台を使う（他の節の例と番号がぶつからないように）。
