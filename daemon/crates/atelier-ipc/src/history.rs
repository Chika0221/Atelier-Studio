//! キーマップの適用済みの履歴の DTO（ipc.md §4.17〜§4.21・§5.8）。
//!
//! 形の正は `protocol/ipc.md`。`message.rs` から `pub use` しているので、
//! 使う側は `atelier_ipc::message::*` だけで足りる。
//!
//! [`HistoryEntry`] は IPC の形であると同時に `history.json` に保存する形でもある（同じものを2回定義しない）。

use serde::{Deserialize, Serialize};

/// 出どころ（ipc.md「HistoryEntry」の `source`）。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum HistorySource {
    /// GUI からの `keymap.apply` / `keymap.set_key`。
    Gui,
    /// CLI（後で使う）。
    Cli,
    /// AI エージェント（後で使う）。
    Agent,
    /// 外部変更の取り込み（Vial・もう1台の PC など）。
    External,
    /// 試し打ちの復帰（時間切れ・今すぐ戻す・undo）。
    Trial,
}

/// 対象（`target`）。今記録するのは `keymap` だけ。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum HistoryTarget {
    Keymap,
}

/// KeymapState（キーマップ全体。`keymap[layer][row][col]`）。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct KeymapState {
    pub layers: u8,
    pub rows: u8,
    pub cols: u8,
    pub keymap: Vec<Vec<Vec<u16>>>,
}

impl KeymapState {
    /// レイヤー数・行数・列数が同じか（違う形の状態どうしは比べられない）。
    pub fn same_shape(&self, other: &Self) -> bool {
        (self.layers, self.rows, self.cols) == (other.layers, other.rows, other.cols)
    }

    /// 値が違うキー（layer → row → col の順）。形が違えば空。
    pub fn diff(&self, after: &Self) -> Vec<KeyDiff> {
        let mut out = Vec::new();
        if !self.same_shape(after) {
            return out;
        }
        for (l, (bl, al)) in self.keymap.iter().zip(&after.keymap).enumerate() {
            for (r, (br, ar)) in bl.iter().zip(al).enumerate() {
                for (c, (&b, &a)) in br.iter().zip(ar).enumerate() {
                    if b != a {
                        out.push(KeyDiff {
                            layer: l as u8,
                            row: r as u8,
                            col: c as u8,
                            before: b,
                            after: a,
                        });
                    }
                }
            }
        }
        out
    }
}

/// KeyDiff（変わったキー1個）。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct KeyDiff {
    pub layer: u8,
    pub row: u8,
    pub col: u8,
    pub before: u16,
    pub after: u16,
}

/// 対象ごとの変更前・変更後（`target` で形が決まる）。
///
/// `tag = "target"` は「`target` の値で variant を選ぶ」指定。[`HistoryEntry`] に `flatten` で埋め込むので、
/// JSON 上は `{"target": "keymap", "before": …, "after": …}` と平らに並ぶ。
/// 将来 `Profile { before: ProfileState, after: ProfileState }` などを足す。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "target", rename_all = "snake_case")]
pub enum HistoryChange {
    Keymap { before: KeymapState, after: KeymapState },
}

impl HistoryChange {
    pub fn target(&self) -> HistoryTarget {
        match self {
            Self::Keymap { .. } => HistoryTarget::Keymap,
        }
    }
}

/// HistoryEntry（履歴1件。§4.18 の result と `history.json` の中身）。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HistoryEntry {
    pub id: u64,
    pub at: String,
    pub source: HistorySource,
    pub summary: String,
    #[serde(flatten)]
    pub change: HistoryChange,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub approval: Option<String>,
}

/// HistorySummary に入れる変わったキーの上限。
pub const SUMMARY_CHANGES_MAX: usize = 8;

impl HistoryEntry {
    /// 一覧用の形（before / after の代わりに変わったキー）。
    pub fn to_summary(&self) -> HistorySummary {
        let HistoryChange::Keymap { before, after } = &self.change;
        let diff = before.diff(after);
        HistorySummary {
            id: self.id,
            at: self.at.clone(),
            source: self.source,
            target: self.change.target(),
            summary: self.summary.clone(),
            approval: self.approval.clone(),
            changed_count: diff.len() as u32,
            changes: diff.into_iter().take(SUMMARY_CHANGES_MAX).collect(),
        }
    }
}

/// HistorySummary（一覧の1件）。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HistorySummary {
    pub id: u64,
    pub at: String,
    pub source: HistorySource,
    pub target: HistoryTarget,
    pub summary: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub approval: Option<String>,
    pub changed_count: u32,
    pub changes: Vec<KeyDiff>,
}

/// §4.17 `history.list` の result。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HistoryListResult {
    pub keyboard_uid: String,
    pub cursor: u64,
    pub entries: Vec<HistorySummary>,
}

/// `{id}`（int）だけの params（§4.18 `history.get`・§4.21 `history.goto`）。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct HistoryIdParams {
    pub id: u64,
}

/// §4.18 `history.get` の result。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HistoryGetResult {
    pub entry: HistoryEntry,
}

/// §4.19〜§4.21 `history.undo` / `history.redo` / `history.goto` の result。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HistoryMoveResult {
    pub cursor: u64,
    pub keymap: KeymapState,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub entry: Option<HistorySummary>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub external: Option<HistorySummary>,
}

/// §5.8 `history.changed` の data。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HistoryChanged {
    pub keyboard_uid: String,
    pub cursor: u64,
    /// 今回足した項目の出どころ（足したときだけ。2026-12-19 追加）。`cli` / `agent` のとき GUI は「AI が変更」を出す。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub source: Option<HistorySource>,
    /// 今回足した（または現在地を動かした先の）項目の id。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub entry_id: Option<u64>,
    /// 今回の項目で変わったキーの数。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub changed_count: Option<u32>,
}
