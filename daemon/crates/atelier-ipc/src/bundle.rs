//! マクロ・ユーザー定義アクションのインポート・エクスポートの DTO（ipc.md §4.28〜§4.30）。
//!
//! 形の正は `protocol/ipc.md`。`message.rs` から `pub use` している。
//! `.atpack` の中身（`pack`）は GUI がファイルとして読み書きし、デーモンとは JSON の値でやり取りする
//! （デーモンに任意のファイルパスを読み書きさせないため）。

use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::macros::MacroDto;

/// 書き出し・取り込みの対象の種類。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum BundleKind {
    Macro,
    Action,
}

/// `.atpack` に入れるアクションのファイル1個。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PackFile {
    /// アクションのディレクトリからの `/` 区切りの相対パス。
    pub path: String,
    /// 中身（base64。標準のアルファベット・`=` 詰め）。
    pub content_base64: String,
}

/// `.atpack` に入れるユーザー定義アクション1個。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PackAction {
    pub id: String,
    pub files: Vec<PackFile>,
}

/// `.atpack` の中身（§4.28）。承認記録は含めない。
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PackDto {
    pub format: u64,
    #[serde(default)]
    pub macros: Vec<MacroDto>,
    #[serde(default)]
    pub actions: Vec<PackAction>,
}

/// §4.28 `bundle.export` の params。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct BundleExportParams {
    pub kind: BundleKind,
    pub id: String,
}

/// §4.28 `bundle.export` の result。
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct BundleExportResult {
    pub pack: PackDto,
}

/// §4.29 `bundle.inspect` の params。`pack` は読み込んだ `.atpack` の中身そのまま（検証はデーモンがする）。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct BundlePackParams {
    pub pack: Value,
}

/// §4.29 `.atpack` の中のマクロ。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PackMacroInfo {
    pub id: String,
    pub name: String,
    pub action_count: u32,
    /// `custom` で呼んでいるユーザー定義アクションの ID。
    pub uses: Vec<String>,
    /// `call_macro` で直接呼ぶマクロの ID。
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub calls: Vec<String>,
    /// 同じ ID のマクロが既にあるか。
    pub exists: bool,
}

/// §4.29 ファイル一覧の1行。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PackFileInfo {
    pub path: String,
    pub size: u64,
}

/// §4.29 `.atpack` の中のユーザー定義アクション。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PackActionInfo {
    pub id: String,
    pub name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
    pub files: Vec<PackFileInfo>,
    /// 同じ ID のアクションが既にあるか。
    pub exists: bool,
}

/// §4.29 `bundle.inspect` の result。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct BundleInspectResult {
    pub macros: Vec<PackMacroInfo>,
    pub actions: Vec<PackActionInfo>,
}

/// §4.30 ID が重なるときの扱い。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ConflictResolution {
    Skip,
    Rename,
    Overwrite,
}

/// §4.30 項目ごとの選択。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ImportResolution {
    pub kind: BundleKind,
    pub id: String,
    pub resolution: ConflictResolution,
}

/// §4.30 `bundle.import` の params。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct BundleImportParams {
    pub pack: Value,
    /// ID が重なる項目の扱い。書かれていない項目、重ならない項目は無視（重ならないものは常に追加）。
    #[serde(default)]
    pub resolutions: Vec<ImportResolution>,
}

/// §4.30 取り込み結果の `outcome`。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ImportOutcome {
    Added,
    Renamed,
    Overwritten,
    Skipped,
}

/// §4.30 取り込み結果の1行。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ImportedItem {
    pub id: String,
    pub outcome: ImportOutcome,
    /// `renamed` のとき、実際に付けた ID。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub new_id: Option<String>,
}

/// §4.30 `bundle.import` の result。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct BundleImportResult {
    pub macros: Vec<ImportedItem>,
    pub actions: Vec<ImportedItem>,
}
