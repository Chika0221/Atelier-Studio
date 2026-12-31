//! Atelier のデーモンが使う、I/O を持たない純粋なロジック。
//!
//! - [`layout`]: Vial の配列定義（vial.json の `layouts.keymap` = KLE 形式）を解釈する
//! - [`keymap`]: レイヤー × (row, col) → keycode のモデル
//! - [`keycode`]: キーコードのバージョン（Vial プロトコル 5 / 6）と、書き込みを禁じるキーコードの判定
//! - [`keycode_names`]: キーコードの名前（CLI の YAML 用）
//! - [`guard`]: エージェント向けのガードレール G3（脱出経路）・G4（禁止キーコード）の検査
//! - [`macros`] — マクロ・ユーザー定義アクションのモデルと検証、キー名の表
//! - [`geometry`] — 配列図のキーの並べ方
//! - [`popup`] — デーモンとポップアップ（atelier-popup）の間でやり取りする表示内容
//!
//! ファイル・HID・OS API は一切呼ばない（docs/directory-structure.md §3.1）。

pub mod geometry;
pub mod guard;
pub mod keycode;
pub mod keycode_names;
pub mod keymap;
pub mod layout;
pub mod macros;
pub mod popup;
