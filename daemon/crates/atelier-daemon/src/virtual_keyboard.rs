//! 実機なしで開発するための「仮想キーボードモード」。
//!
//! 環境変数 [`ENV_VAR`] が `1` のとき、hidapi の代わりに `atelier_hid::fake` の偽キーボードを使う。
//! 実機の HID は初期化も列挙もしない。キーマップはメモリ上だけで、再起動すると初期状態に戻る。

use std::ffi::OsStr;
use std::sync::{Arc, Mutex};

use atelier_core::keycode::KeycodeVersion;
use atelier_core::keycode_names::parse_keycode;
use atelier_core::layout::VialDefinition;
use atelier_hid::HidBackend;
use atelier_hid::fake::{FakeBackend, FakeState};

/// 仮想キーボードモードを選ぶ環境変数。
pub const ENV_VAR: &str = "ATELIER_FAKE_KEYBOARD";

/// 配列定義（実機ではファームから読む vial.json）。ビルド時に実行ファイルへ埋め込む。
const VIAL_JSON: &str = include_str!("../assets/virtual_vial.json");

const LAYERS: u8 = 4;

/// 適用履歴はキーボードごと（UID ごと）に分かれるので、起動のたびに変わらない固定値にする。
const UID: u64 = 0x4154_4C52_5649_5254; // ASCII で "ATLRVIRT"

/// レイヤー 0 の初期値。`[row][col]` の順で、ここに無い位置は `KC_NO`。
const LAYER0: &[&[&str]] = &[
    &["ESC", "Q", "W", "E", "R", "T", "Y", "U", "I", "O", "P", "BSPC"],
    &["TAB", "A", "S", "D", "F", "G", "H", "J", "K", "L", "SCLN", "ENT"],
    &[
        "LSFT", "Z", "X", "C", "V", "B", "N", "M", "COMM", "DOT", "UP", "MO(3)",
    ],
    // 0x0F00 は Hyper（LCTL + LSFT + LALT + LGUI の修飾だけ）。(3,4) は空き、(3,5) は無印のキー
    &[
        "0x0F00", "LGUI", "LALT", "MO(2)", "NO", "NO", "MO(1)", "HOME", "END", "LEFT", "DOWN", "RGHT",
    ],
    // MODL / MODR。キーコードの意味が未確定なので、仮に KC_NO を置く
    &["NO", "NO"],
];

/// [`ENV_VAR`] の値から、仮想モードを使うかを決める。
///
/// 打ち間違いで黙って実機に書き込まないように、知らない値はエラーにする。
/// 環境変数を直接読まず値を引数で受けるのは、テストしやすくするため。
pub fn is_enabled(value: Option<&OsStr>) -> Result<bool, String> {
    let Some(value) = value else {
        return Ok(false);
    };
    match value.to_str() {
        Some("" | "0") => Ok(false),
        Some("1") => Ok(true),
        _ => Err(format!(
            "{ENV_VAR} の値 {value:?} は使えません。仮想キーボードを使うなら 1、実機を使うなら 0 か未設定にしてください"
        )),
    }
}

/// 仮想キーボードが1台挿さっている状態のバックエンドを作る。
///
/// `Box<dyn HidBackend>` は「`HidBackend` を実装した何か」を入れる箱（Dart で抽象クラス型の
/// 変数に実装を入れるのに近い）。呼ぶ側は実機用と同じ型として扱える。
pub fn backend() -> Box<dyn HidBackend> {
    log::warn!("仮想キーボードを使用中です。実機には触れません。キーマップは再起動で初期状態に戻ります");

    let mut info = FakeBackend::raw_hid_info("virtual://atelier-board");
    info.manufacturer = Some("Atelier (Virtual)".into());
    info.product = Some("Atelier Board (Virtual)".into());

    // `Arc<Mutex<_>>` は共有して書き換えるための入れ物。バックエンドと、そこから開いた
    // デバイスが同じキーマップを読み書きするので、開き直しても書いた値が残る。
    let state = Arc::new(Mutex::new(initial_state()));
    Box::new(FakeBackend {
        devices: vec![(info, Some(state))],
    })
}

/// 初期キーマップを入れた偽キーボード。
fn initial_state() -> FakeState {
    // 埋め込んだ固定のデータなので、失敗したらプログラムの誤り（テストで確かめる）
    let definition = VialDefinition::parse(VIAL_JSON).expect("仮想キーボードの定義が不正");
    let mut state = FakeState::new(LAYERS, definition.rows, definition.cols, VIAL_JSON);
    state.uid = UID;
    let version = KeycodeVersion::from_vial_protocol(state.vial_protocol);
    let code = |name: &str| parse_keycode(version, name).expect("初期キーマップの名前が不正");

    for (row, names) in (0..).zip(LAYER0) {
        for (col, name) in (0..).zip(names.iter()) {
            state.set(0, row, col, code(name));
        }
    }
    // レイヤー 1 以降は、配列にあるキーだけ透過にする
    for layer in 1..LAYERS {
        for key in &definition.keys {
            state.set(layer, key.row, key.col, code("TRNS"));
        }
    }
    state
}

#[cfg(test)]
mod tests {
    use std::collections::HashSet;

    use atelier_ipc::message::*;
    use atelier_ipc::server::Broadcaster;

    use super::*;
    use crate::app::App;

    #[test]
    fn mode_is_selected_only_by_1() {
        let check = |v: &str| is_enabled(Some(OsStr::new(v)));
        assert_eq!(is_enabled(None), Ok(false));
        assert_eq!(check(""), Ok(false));
        assert_eq!(check("0"), Ok(false));
        assert_eq!(check("1"), Ok(true));
        for bad in ["true", "yes", "2", " 1"] {
            assert!(check(bad).unwrap_err().contains(ENV_VAR), "{bad}");
        }
    }

    #[test]
    fn definition_has_50_keys_placed_as_in_kle() {
        let def = VialDefinition::parse(VIAL_JSON).unwrap();
        assert_eq!((def.rows, def.cols), (5, 12));
        assert_eq!(def.keys.len(), 50);
        let positions: HashSet<(u8, u8)> = def.keys.iter().map(|k| (k.row, k.col)).collect();
        assert_eq!(positions.len(), 50);

        let at = |row, col| {
            let k = def.keys.iter().find(|k| k.row == row && k.col == col).unwrap();
            (k.x, k.y, k.w)
        };
        assert_eq!(at(0, 0), (0.0, 0.0, 1.0)); // Esc
        assert_eq!(at(0, 6), (10.5, 0.0, 1.0)); // Y
        assert_eq!(at(1, 0), (0.0, 1.0, 1.25)); // Tab
        assert_eq!(at(1, 11), (15.25, 1.0, 1.25)); // Enter
        assert_eq!(at(2, 11), (15.0, 2.0, 1.5)); // Layer3
        assert_eq!(at(3, 0), (0.5, 3.0, 1.0)); // Hyper
        assert_eq!(at(3, 6), (10.0, 3.0, 1.0)); // Layer1
        assert_eq!(at(4, 0), (5.0, 4.0, 1.5)); // MODL
        assert_eq!(at(4, 1), (10.0, 4.0, 1.5)); // MODR
    }

    fn connected() -> App {
        let mut app = App::new(backend(), Broadcaster::default());
        app.rescan(true);
        assert_eq!(
            app.status().status,
            KeyboardState::Connected,
            "{:?}",
            app.status()
        );
        app
    }

    fn keymap(app: &mut App) -> KeymapResult {
        serde_json::from_value(app.handle(Request::KeymapGet).unwrap()).unwrap()
    }

    #[test]
    fn app_connects_reads_writes_and_resets() {
        let mut app = connected();
        let info = app.status().keyboard.clone().unwrap();
        assert_eq!(info.name, "Atelier Board (Virtual)");
        assert_eq!(info.keyboard_uid, "41544c5256495254");

        let initial = keymap(&mut app);
        assert_eq!((initial.layers, initial.keycode_version), (4, 6));
        let layer0 = &initial.keymap[0];
        assert_eq!(layer0[0][0], 0x29); // ESC
        assert_eq!(layer0[2][11], 0x5223); // MO(3)
        assert_eq!(layer0[3][0], 0x0F00); // Hyper
        assert_eq!(layer0[3][3], 0x5222); // MO(2)
        assert_eq!(layer0[3][11], 0x4F); // RGHT
        assert_eq!(layer0[4][0], 0x00); // MODL
        for layer in &initial.keymap[1..] {
            assert_eq!(layer[0][0], 0x01);
            assert_eq!(layer[4][1], 0x01);
            assert_eq!(layer[4][2], 0x00); // 配列に無い位置
        }

        app.handle(Request::KeymapSetKey(SetKeyParams {
            layer: 1,
            row: 0,
            col: 0,
            keycode: 0x04,
            expected: 0x01,
        }))
        .unwrap();
        // 開き直しても値は残る
        app.rescan(true);
        assert_eq!(keymap(&mut app).keymap[1][0][0], 0x04);

        // バックエンドを作り直す（= デーモンの再起動）と初期値に戻る
        assert_eq!(keymap(&mut connected()).keymap, initial.keymap);
    }
}
