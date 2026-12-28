//! CLI・エージェントからのマクロの承認待ちの DTO（ipc.md §4.35〜§4.37）。
//!
//! 形の正は `protocol/ipc.md`。`message.rs` から `pub use` している。

use serde::{Deserialize, Serialize};

use crate::macros::{ActionDetail, CalledMacro};

/// 何の承認か。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum MacroReviewKind {
    Save,
    Delete,
    Test,
}

/// 承認画面に出す内容の全部（`Pending.macro`）。承認の時点で作り直して、同じときだけ実行する。
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct MacroReview {
    pub kind: MacroReviewKind,
    pub id: String,
    pub name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub before: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub after: Option<String>,
    pub actions: Vec<ActionDetail>,
    pub macros: Vec<CalledMacro>,
    pub used_by: Vec<String>,
    /// 上の内容の SHA-256（hex）。
    pub digest: String,
}

/// §4.35 `macro.request_apply` の params。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MacroRequestApplyParams {
    pub plan_id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub wait_secs: Option<u32>,
    /// 承認を待たずに、承認待ちの ID だけを返してもらう（§4.41。2026-12-28 追加）。
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub no_wait: bool,
}

/// §4.36 `macro.request_test` の params。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MacroRequestTestParams {
    pub id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub wait_secs: Option<u32>,
    /// 承認を待たずに、承認待ちの ID だけを返してもらう（§4.41。2026-12-28 追加）。
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub no_wait: bool,
}

/// §4.37 `approval.approve_macro` の params。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ApproveMacroParams {
    pub id: String,
    /// 画面に表示した [`MacroReview::digest`]。
    pub digest: String,
}
