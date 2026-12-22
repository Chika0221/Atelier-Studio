//! マクロ・ユーザー定義アクションの DTO（ipc.md §4.8〜§4.16・§5.5〜§5.7）。
//!
//! 形の正は `protocol/ipc.md`。`message.rs` から `pub use` しているので、
//! 使う側は `atelier_ipc::message::*` だけで足りる。
//!
//! core（`atelier_core::macros`）の型はここに出さず、デーモンが詰め替える（docs/directory-structure.md §3.1）。

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

// ---------------------------------------------------------------------------
// マクロ
// ---------------------------------------------------------------------------

/// Action（ipc.md「Action」）。`type` で見分ける。
///
/// serde の `tag = "type"` は「`type` の値で variant を選ぶ」指定（Dart の sealed class + switch に近い）。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum MacroActionDto {
    SendKeys {
        keys: Vec<String>,
    },
    PasteText {
        text: String,
        /// `false` は書かない（以前のマクロの `.atmacro` の内容＝ハッシュを変えないため）。
        #[serde(default, skip_serializing_if = "std::ops::Not::not")]
        expand: bool,
    },
    OpenApp {
        app: String,
    },
    OpenUrl {
        url: String,
    },
    Media {
        /// 値の検証は core（知らない値に分かりやすいエラーを出すため、ここでは文字列）。
        command: String,
    },
    RunCommand {
        command: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        timeout_ms: Option<u64>,
    },
    TransformPaste {
        command: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        timeout_ms: Option<u64>,
    },
    Delay {
        ms: u64,
    },
    Notify {
        text: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        title: Option<String>,
    },
    Custom {
        action: String,
        #[serde(default, skip_serializing_if = "Map::is_empty")]
        params: Map<String, Value>,
    },
    CallMacro {
        #[serde(rename = "macro")]
        target: String,
    },
}

/// Macro（`{id, name, actions}`。MacroFile から `format` を除いたもの）。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MacroDto {
    pub id: String,
    pub name: String,
    pub actions: Vec<MacroActionDto>,
}

/// MacroStatus / ActionStatus（ipc.md「状態」）。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ApprovalStatus {
    Approved,
    Unapproved,
    Modified,
    Invalid,
    /// §5.7 `action.changed` だけで使う。
    Removed,
}

/// §4.8 MacroSummary。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MacroSummary {
    pub id: String,
    pub name: String,
    pub revision: String,
    pub status: ApprovalStatus,
    pub action_count: u32,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub message: Option<String>,
}

/// §4.8 `macro.list` の result。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MacroListResult {
    pub macros: Vec<MacroSummary>,
}

/// `{id}` だけの params（§4.9 `macro.get`・§4.12 `macro.test`・§4.14 `action.get`）。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct IdParams {
    pub id: String,
}

/// §4.9 `macro.get` の result。
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct MacroGetResult {
    #[serde(rename = "macro")]
    pub definition: MacroDto,
    pub revision: String,
    pub status: ApprovalStatus,
}

/// §4.10 `macro.plan` の params。`op` で見分ける。
///
/// `macro` は Rust の予約語なので、フィールド名は `definition` にして JSON 上の名前だけ `macro` にする。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "op", rename_all = "snake_case")]
pub enum MacroPlanParams {
    Create {
        #[serde(rename = "macro")]
        definition: MacroDto,
    },
    Update {
        #[serde(rename = "macro")]
        definition: MacroDto,
        base_revision: String,
    },
    Delete {
        id: String,
        base_revision: String,
    },
}

/// §4.10 の `op`。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum MacroOp {
    Create,
    Update,
    Delete,
}

/// §4.10 `macro.plan` の result。
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct MacroPlanResult {
    pub plan_id: String,
    pub op: MacroOp,
    pub id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub base_revision: Option<String>,
    pub expires_in_ms: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub before: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub after: Option<String>,
    pub actions: Vec<ActionDetail>,
    /// `call_macro` で呼ぶマクロ（間接も含む）。
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub macros: Vec<CalledMacro>,
    /// `delete` のとき、このマクロを呼んでいるマクロ ID。
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub used_by: Vec<String>,
}

/// §4.10 CalledMacro。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CalledMacro {
    pub id: String,
    pub name: String,
    pub status: ApprovalStatus,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub content: Option<String>,
}

/// `{plan_id}` だけの params（§4.11 `macro.apply`・§4.16 `action.apply`）。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PlanIdParams {
    pub plan_id: String,
}

/// §4.11 `macro.apply` の result。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MacroApplyResult {
    pub op: MacroOp,
    pub id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub revision: Option<String>,
}

/// §4.12 `macro.test` の result。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MacroTestResult {
    pub id: String,
    pub duration_ms: u64,
}

// ---------------------------------------------------------------------------
// ユーザー定義アクション
// ---------------------------------------------------------------------------

/// Param の `type`。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ParamType {
    String,
    Number,
    Boolean,
    Choice,
}

/// Param（引数の定義1個）。
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ParamDto {
    pub name: String,
    #[serde(rename = "type")]
    pub kind: ParamType,
    #[serde(default)]
    pub required: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub default: Option<Value>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub choices: Option<Vec<String>>,
}

/// ActionFile の `run`（OS 別のスクリプト）。
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct RunDto {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub linux: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub windows: Option<String>,
}

/// §4.13 ActionSummary。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ActionSummary {
    pub id: String,
    pub name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
    pub status: ApprovalStatus,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub hash: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub message: Option<String>,
}

/// §4.13 `action.list` の result。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ActionListResult {
    pub actions: Vec<ActionSummary>,
}

/// §4.14 FileEntry。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FileEntry {
    pub path: String,
    pub size: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub content: Option<String>,
}

/// §4.14 FileChange の `change`。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum FileChangeKind {
    Added,
    Removed,
    Modified,
}

/// §4.14 FileChange。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FileChange {
    pub path: String,
    pub change: FileChangeKind,
}

/// §4.14 ActionDetail。
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ActionDetail {
    pub id: String,
    pub name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
    pub status: ApprovalStatus,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub hash: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub message: Option<String>,
    pub params: Vec<ParamDto>,
    pub run: RunDto,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub timeout_ms: Option<u64>,
    pub files: Vec<FileEntry>,
    pub changed_files: Vec<FileChange>,
    /// アクションのディレクトリの絶対パス（GUI の［フォルダを開く］用。デーモンは常に入れる）。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub dir: Option<String>,
}

/// §4.14 `action.get` の result。
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ActionGetResult {
    pub action: ActionDetail,
}

/// §4.15 の `op`。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ActionOp {
    Approve,
    Remove,
}

/// §4.15 `action.plan` の params。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ActionPlanParams {
    pub op: ActionOp,
    pub id: String,
}

/// §4.15 `action.plan` の result。
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ActionPlanResult {
    pub plan_id: String,
    pub op: ActionOp,
    pub id: String,
    pub hash: String,
    pub expires_in_ms: u64,
    pub action: ActionDetail,
    pub used_by: Vec<String>,
}

/// §4.16 `action.apply` の result。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ActionApplyResult {
    pub op: ActionOp,
    pub id: String,
    pub status: ApprovalStatus,
}

// ---------------------------------------------------------------------------
// イベント
// ---------------------------------------------------------------------------

/// §5.5 の `change`。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum MacroChangeKind {
    Created,
    Updated,
    Deleted,
}

/// §5.5 `macro.changed` の data。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MacroChanged {
    pub id: String,
    pub change: MacroChangeKind,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub revision: Option<String>,
}

/// §5.6 `macro.executed` の data。**中身（テキスト・出力）は入れない**。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MacroExecuted {
    pub id: String,
    pub ok: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub error_code: Option<crate::message::ErrorCode>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub message: Option<String>,
}

/// §5.7 `action.changed` の data。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ActionChanged {
    pub id: String,
    pub status: ApprovalStatus,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub message: Option<String>,
}

/// §4.31 `action.create` の params。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ActionCreateParams {
    pub id: String,
    pub name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
}

/// §4.31 `action.create` の result。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ActionCreateResult {
    pub id: String,
    /// 常に `unapproved`。
    pub status: ApprovalStatus,
    /// 作ったディレクトリの絶対パス。
    pub dir: String,
}
