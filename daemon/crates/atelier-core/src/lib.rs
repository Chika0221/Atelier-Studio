//! Atelier のデーモンが使う、I/O を持たない純粋なロジック。
//!
//! - [`layout`]: Vial の配列定義（vial.json の `layouts.keymap` = KLE 形式）を解釈する
//! - [`keymap`]: レイヤー × (row, col) → keycode のモデル
//! - [`keycode`]: キーコードのバージョン（Vial プロトコル 5 / 6）と、書き込みを禁じるキーコードの判定
//! - [`macros`] — マクロ・ユーザー定義アクションのモデルと検証、キー名の表
//!
//! ファイル・HID・OS API は一切呼ばない（docs/directory-structure.md §3.1）。

pub mod keycode;
pub mod keymap;
pub mod layout;
pub mod macros;
