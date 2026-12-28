//! `atelier guide`: エージェント向けの自己記述（上位仕様 7.7.6）。使い方の本文はここに一本化する。

pub const GUIDE: &str = r#"# atelier CLI ガイド（AI エージェント向け）

`atelier` はキーボード（Vial）のキーマップとマクロを、常駐デーモン経由で読み書きする CLI です。
**書き込みは、必ずユーザーがデスクトップで承認するまで反映されません。** 勝手に承認を回避しようとしないでください。

## まず読む（どれも何も書きません）

```bash
atelier diag                        # 繋がらないときの原因と対処、CLI とデーモンのバージョン
atelier keymap show --layer 0       # 配列図の形で見る（--layer を省くと全レイヤー）
atelier layout                      # 座標 R<row>C<col> と物理位置の対応表
atelier keycodes --search 音量      # 名前で書けるキーコードを探す
```

- `keymap show` の `__` は透過、`XX` は何もしないキー、`*1` は下の一覧にある長い名前です。回転したキーは傾けずに描きます。
- `layout` の左右（`side_by_x`）は x 座標だけから分けた目安です。指の担当は分かりません。

## 推奨の手順（export → 編集 → diff → apply）

```bash
atelier keymap export -o km.yaml   # 実機を読み、revision つきの YAML を書く
# km.yaml を編集する（変えたいキーだけ書き換える。書かなかったキーは触られない）
atelier keymap diff km.yaml        # 書いたらどうなるかと、安全装置の結果を見る（何も書かない）
atelier keymap apply km.yaml       # 差分だけを書く。デスクトップでの承認を待つ
```

- 1キーだけなら `atelier keymap set <layer> <row>,<col> <keycode>`（内部的には1件の apply）。
- 失敗したら `--json` の `error.hint` に次の手が書いてあります。まず読んでください。
- `diff` の段階で安全装置に引っかかるものは直せます。**承認を待つ前に `diff` を通してください。**

## 試し打ち（`--trial`）

```bash
atelier keymap apply km.yaml --trial        # 60 秒だけ適用する
atelier keymap apply km.yaml --trial 120    # 秒数は 5〜600
```

- **ユーザーに「試してみてほしい」ときだけ付けます。** 普段の変更には付けません。
- 承認の後に書き、ユーザーが GUI かトレイの［維持］を押さなければ、秒数が過ぎると自動で元に戻ります。**あなた（CLI）は維持できません。**
- 書けた時点でコマンドは終了コード 0 で戻ります。残り秒数は `atelier status`（`--json` の `trial`）で分かります。
- 試し打ち中は、ほかの書き込み（`apply`・`set`・`redo`）はできません（終了コード 9、`TRIAL_ACTIVE`）。すぐ戻すなら `atelier undo`。
- 実行したら「試し打ち中なので、残すなら［維持］を押してください」とユーザーに伝えてください。

## 承認を待たない（`--no-wait`）

```bash
atelier keymap apply km.yaml --no-wait      # 承認待ちの ID だけ返して、終了コード 0 で終わる
atelier pending status p1                   # 後で結果を見る
```

- `keymap apply` / `keymap set` / `redo` / `macro apply` / `macro delete` / `macro test` に付けられます。
- **終了コード 0 でも、まだ何も反映していません。** `--json` では `"queued":true,"applied":false` と `approval_id` が返ります。
  承認が要らないとき（変更が無いなど）は、`--no-wait` が無いときと同じ結果になります。
- 期限（`--timeout`、既定 120 秒、最大 600 秒）は同じです。期限内にユーザーが承認しなければ何も反映しません。
- `pending status` の `state` は `pending` / `approved`（終了コード 0）、`rejected`（6）、`expired`（7）、`failed`（1）。
  このコマンドは状態を読めていれば `"ok":true` です。`state` を見てください。
- `macro test` は、承認された時点で `approved` になります。実行に失敗すると後から `failed` に変わります。
- `--trial` と一緒に使うと、承認された時点で試し打ちが始まります。
- 結果はデーモンのメモリに直近 50 件だけです。デーモンを再起動すると消え、ID は `p1` から振り直されます。
- **承認は CLI からはできません。** ユーザーにデスクトップで承認してもらってください。

## Vialモード

```bash
atelier vial-mode on     # デーモンがキーボードを手放す（Vial アプリで編集できるようになる）
atelier vial-mode off    # 開き直す。Vial で変えた分は履歴に取り込まれる
```

- **ユーザーに頼まれたときだけ切り替えます。** オンの間は、読み書きがすべて終了コード 5 になります。承認は要りません。
- 試し打ち中に `on` にすると、先に元に戻します。戻せなければ切り替えずにエラーになります。

## 音声

`atelier audio sessions` は再生中のアプリの一覧（`id` が論理名）です。CLI から音量は変えられません。

## マクロ

マクロは「名前付きのアクション列」で、**任意のコマンドを実行できます**。保存と削除は**対話的でも必ず**デスクトップの承認が要り、
あなた（非対話）は**実行にも毎回**承認が要ります。`--yes` では飛ばせません。

```bash
atelier macro list                        # ID と承認の状態
atelier macro show <id>                   # 中身を見る
atelier macro export <id> -o m.yaml       # revision つきの YAML を書き出す（新規は自分で書く）
atelier macro diff m.yaml                 # 何が変わるかを見る（何も書かない）
atelier macro apply m.yaml                # 新規作成・更新（承認を待つ）
atelier macro delete <id>                 # 削除（承認を待つ）
atelier macro test <id>                   # 1回実行（承認を待つ。承認済みのマクロだけ）
```

新しいマクロの YAML（`revision` は書きません。更新のときは export の `revision` を消さないでください）:

```yaml
id: hello            # 英小文字・数字・_・-
name: あいさつ
actions:
- type: notify       # send_keys(keys) / paste_text(text, expand) / open_app(app) / open_url(url)
  text: こんにちは   # media(command) / run_command(command, timeout_ms) / transform_paste(command, timeout_ms)
                     # delay(ms) / notify(text, title) / custom(action, params) / call_macro(macro)
```

- 承認の画面には全アクションの中身が出ます。**登録の前に、何をするマクロかをユーザーに説明してください。**
- 承認待ちの間にマクロ（実行では呼び先とアクションも）が変わると、何もせず終了コード 9 で止まります。
- ユーザー定義アクション（`custom` の呼び先）の登録・変更と、`.atpack` の取り込みは CLI からはできません。

## 座標とキーコード

- 座標は `R<row>C<col>`（0 始まりのマトリクス座標）。`keymap export` に出ている座標だけが使えます。
- キーコードは QMK 風の名前（`KC_A`、`KC_LCTL`、`KC_ENT`、`MO(1)`、`TO(0)`、`TG(2)` …）か、16 進（`"0x7E40"`）。
  メディアキー（`KC_MUTE`・`KC_VOLU`・`KC_MPLY` など）も名前で書けます。一覧は `atelier keycodes`。
  知らない番号（Tap Dance など）は 16 進のまま書き戻せば壊れません。**意味の分からない 16 進は書き換えないでください。**
- `revision` は export した時点のキーマップ全体のハッシュです。**消さないでください。**
  export の後に実機が変わっていたら、apply は書かずに終了コード 9 で止まります（読み直してやり直す）。

## 安全装置（ガードレール）

非対話（あなたのように標準入力が端末でない、または `ATELIER_AGENT_SESSION=1`）の呼び出しには、次が掛かります。
`--yes` は無視されます。

| 検査 | 内容 |
| --- | --- |
| G2 revision 照合 | export 後に実機が変わっていたら書かない（終了コード 9） |
| G3 脱出経路 | 書いた後のレイヤー0 に英字 26・Enter・Esc・Backspace が残っていること、どのレイヤーからもレイヤー0 へ戻れること。満たさなくなる変更は拒否（終了コード 8） |
| G4 禁止キーコード | `QK_BOOT`・`QK_REBOOT`・`QK_CLEAR_EEPROM` は書けない（終了コード 8） |
| G5 件数の上限 | 1回の apply で変えられるのは **24 キーまで**。多いときはレイヤーやエリアごとに分けて、1回ずつ承認を受ける（終了コード 8） |
| G7 承認 | デスクトップの承認ダイアログで人が承認するまで待つ（既定 120 秒。`--timeout 秒` で変更） |
| G8 監査ログ | すべての書き込みが記録される（`atelier log`） |

## 終了コード

| コード | 意味 | あなたがすること |
| --- | --- | --- |
| 0 | 成功 | — |
| 1 | その他のエラー | `error.hint` を読む |
| 2 | 引数・YAML の誤り | 入力を直す |
| 3 | デーモンに繋がらない | ユーザーにデーモンの起動を頼む |
| 4 | キーボードが見えない | ユーザーに接続を確かめてもらう |
| 5 | Vial モード中 | Vial を閉じてもらう |
| 6 | **承認が却下された** | **勝手にやり直さず、ユーザーに理由を聞く** |
| 7 | 承認待ちがタイムアウトした | ユーザーに承認を頼んでから、もう一度実行する |
| 8 | 安全装置に止められた | `error.details.findings` の message に従って案を直す |
| 9 | 競合（export 後に実機が変わった） | `keymap export` からやり直す |

## 出力形式

- `--json`（または環境変数 `ATELIER_OUTPUT=json`）で機械向けの JSON になります。`"schema_version": 1`。
  成功は `{"schema_version":1,"ok":true,...}`、失敗は `{"schema_version":1,"ok":false,"error":{"code","message","hint"}}`。
- `watch` は常に JSON Lines（1 行 1 イベント）です。

## 元に戻す

- `atelier undo`: 直前の書き込みを戻します（承認は要りません。自分の失敗に気づいたらすぐ使ってください）。
- `atelier redo`: 戻した変更をやり直します（承認待ちになります）。
- `atelier history`: 変更履歴の一覧。`atelier log`: 監査ログ（誰が・いつ・何を変えたか）。

## 作法

- 変更を頼まれたら、**まず `diff` の結果をユーザーに説明**してから `apply` してください。
- 却下（終了コード 6）されたら止まり、理由を聞いてください。同じ案（マクロを含む）を黙って再送しないでください。
- キーボードが打てなくなる変更（レイヤー0 の基本キーを消す・`QK_BOOT` など）は作らないでください。
- 打鍵の中身はこの CLI から見えません（見ようとしないでください）。
"#;
