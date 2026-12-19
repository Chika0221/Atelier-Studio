# IPC メッセージ仕様（GUI ↔ デーモン）

> この文書が**正**。変更するときは **この文書 → `fixtures/` → Rust（`atelier-ipc`）→ Dart（`lib/core/ipc/messages.dart`）** の順に直す。
> 背景は仕様書 7.2.2「GUI ↔ デーモン」と `docs/directory-structure.md` §5。

- プロトコルバージョン: **1**
- 状態: 接続・診断・Vialモード・キーボード・キーマップ（全体の読み出し・1キー書き込み・複数キーの［適用］）。残りは §7 の TODO。
- 2026-12-18: §4.4〜§4.6・§5.3〜§5.4 を追加。**追加だけで既存の形は変えていない**ので、プロトコルバージョンは 1 のまま（古いデーモンは新しい要求に `unknown_method` を返す）。
- 2026-12-19: §4.7 `keymap.apply` と、エラーオブジェクトの任意フィールド `data`（§6）を追加。これも追加だけなのでプロトコルバージョンは 1 のまま。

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

### 4.3. `vial_mode.get`

Vialモード中かを返す（仕様書 7.4.1「Vialモード」）。GUI はキーマップ画面を読み取り専用にするかの判断に使う。

params: なし

| result | 型 | 内容 |
| --- | --- | --- |
| `active` | bool | Vialモード中なら `true` |

> Vialモードの切り替えはトレイメニューからだけ行う（GUI からは切り替えない）。

### 4.4. `keyboard.get`

デーモンが見つけた Vial キーボードと、その接続状態を返す。

- キーボードは **VID/PID で決め打ちせず**、Raw HID の usage page `0xFF60` / usage `0x61` のインターフェースを探し、Vial のコマンド（`0xFE 0x00`）に応答するものを使う。複数あれば最初に応答したもの。
- デーモンは抜き挿しを約2秒ごとの列挙で見ている。変わったら §5.3 を送る。

params: なし

| result | 型 | 内容 |
| --- | --- | --- |
| `status` | string | `connected` / `not_found` / `permission_denied` / `unsupported` / `error` |
| `message` | string? | `connected` 以外のときの説明（GUI はそのまま表示してよい） |
| `keyboard` | Keyboard? | `connected` のときだけ |

| `status` | 意味 |
| --- | --- |
| `connected` | 開けて、Vial の定義も読めた |
| `not_found` | usage page `0xFF60` のデバイスが無い |
| `permission_denied` | 見えるが開けない（Linux なら udev ルールが無い） |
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

**Change**

| キー | 型 | 内容 |
| --- | --- | --- |
| `layer` / `row` / `col` | int | 書く位置 |
| `keycode` | int | 書くキーコード（0〜65535） |
| `expected` | int | GUI が思っている今の値（読み込んだ実機の値）。手順 2 の照合に使う |

| result | 型 | 内容 |
| --- | --- | --- |
| `changes` | Applied[] | `params.changes` と同じ順。形は §4.6 の result と同じ（`layer` / `row` / `col` / `before` / `after` / `written`） |

エラー: `invalid_params` / `not_connected` / `vial_mode_active` / `forbidden_keycode` / `conflict` / `verify_failed` / `device_error`

**エラーの `data`**（§6。無いこともあるので GUI は無くても動くこと）

| `code` | `data` | 内容 |
| --- | --- | --- |
| `conflict` | `{"conflicts": Conflict[]}` | 食い違ったキー。Conflict = `layer` / `row` / `col` / `expected` / `actual`（読んだ値） |
| `verify_failed` / `device_error` | `{"applied": Applied[], "failed": Pos}` | `applied` = 止まる前に処理できたキー（`written: false` を含む）。`failed` = 止まったキー（`layer` / `row` / `col`）。手順 2 の読み出し中に通信が切れたときも `applied: []` で入れる |

```jsonc
// 2件目の読み直しが一致しなかった（1件目は書けている）
{"id":8,"error":{"code":"verify_failed","message":"…","data":{
  "applied":[{"layer":0,"row":0,"col":0,"before":4,"after":41,"written":true}],
  "failed":{"layer":0,"row":0,"col":1}}}}
```

> GUI は失敗したら `keymap.get` で読み直し、書けた分は実機側に入ったものとして下書きから外す。

---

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

---

## 6. エラーコード

エラーオブジェクトは `code`・`message` に加えて、任意で `data`（object）を持てる（2026-12-19 追加）。中身は要求ごとに決める（今は §4.7 だけ）。知らない `data` は無視してよい。

| `code` | 意味 |
| --- | --- |
| `unauthorized` | `hello` 前の要求、またはトークン不一致。デーモンは切断する |
| `version_mismatch` | プロトコルバージョン不一致。デーモンは切断する |
| `unknown_method` | 知らない `method` |
| `invalid_params` | `params` の形が違う |
| `vial_mode_active` | Vialモード中のため実行できない（キーマップ書き込みなど） |
| `not_connected` | キーボードが繋がっていない（見つからない・開けない・Vial 非対応） |
| `device_error` | キーボードとの通信に失敗した（応答なし・抜けた・応答が不正） |
| `conflict` | 書く前に読んだ値が、GUI の思っている値（`expected`）と違った。何も書いていない（`keymap.apply` は1件でも違えば全部書かない） |
| `forbidden_keycode` | 本アプリからは書かせないキーコード（`QK_BOOT`）。何も書いていない |
| `verify_failed` | 書いた後に読み直した値が、書いた値と一致しなかった（`keymap.apply` はそこで止める） |
| `internal` | デーモン内部のエラー |

---

## 7. TODO（後で足す）

- [x] キーマップ: レイヤー数 / 全体読み出し / 1キー書き込み（§4.5・§4.6）
- [x] キーマップ: 複数キーの［適用］（キーごとの `expected` で照合。§4.7）
- [ ] キーマップ: 適用済みの履歴（`history.*`・`history_changed`。上位 7.3.2）/ リセット / エンコーダ / レイアウトオプションの変更
- [ ] モジュール: 4ベイの装着状態取得、挿抜イベント、入力値のライブイベント（購読制にするか）
- [ ] レイヤー状態イベント（`0xC3` 由来）
- [ ] プロファイル: 一覧 / 取得 / 保存 / 複製 / インポート・エクスポート
- [ ] 実行中の音声セッション一覧（割り当てダイアログ用）
- [ ] コマンド: 一覧 / 保存 / テスト実行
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
