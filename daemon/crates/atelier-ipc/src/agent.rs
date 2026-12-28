//! CLI・AI エージェント連携の DTO（ipc.md §4.22〜§4.27・§5.9〜§5.10）。
//!
//! 形の正は `protocol/ipc.md`。`message.rs` から `pub use` しているので、使う側は `atelier_ipc::message::*` だけで足りる。
//! [`AuditEntry`] は IPC の形であると同時に `audit.jsonl` の1行の形でもある（同じものを2回定義しない）。

use serde::{Deserialize, Serialize};

use crate::history::{HistorySource, KeyDiff};
use crate::macro_approval::MacroReview;

/// hello で申告するクライアントの種類（ipc.md §4.1）。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ClientKind {
    /// 設定 GUI。省略時もこれ（古い GUI は申告しない）。
    #[default]
    Gui,
    /// CLI `atelier`。
    Cli,
}

/// 呼び出し元（hello の申告をデーモンが解釈したもの）。ガードレールの強さを決める（上位 7.7.5.2）。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct Caller {
    pub kind: ClientKind,
    /// TTY があるか（CLI だけ意味がある）。
    pub interactive: bool,
    /// 環境変数 `ATELIER_AGENT_SESSION=1`。TTY があっても非対話扱いにする。
    pub agent_session: bool,
}

impl Caller {
    pub fn gui() -> Self {
        Self::default()
    }

    /// 人が打った CLI。
    pub fn cli_interactive() -> Self {
        Self {
            kind: ClientKind::Cli,
            interactive: true,
            agent_session: false,
        }
    }

    /// エージェント・スクリプトからの CLI。
    pub fn cli_agent() -> Self {
        Self {
            kind: ClientKind::Cli,
            interactive: false,
            agent_session: false,
        }
    }

    /// 非対話（承認待ち・拒否のガードレールを強く掛ける側）か。GUI は人が操作しているので `false`。
    pub fn is_agentic(&self) -> bool {
        self.kind == ClientKind::Cli && (!self.interactive || self.agent_session)
    }

    /// 履歴・監査ログの出どころ。
    pub fn source(&self) -> HistorySource {
        match (self.kind, self.is_agentic()) {
            (ClientKind::Gui, _) => HistorySource::Gui,
            (ClientKind::Cli, true) => HistorySource::Agent,
            (ClientKind::Cli, false) => HistorySource::Cli,
        }
    }
}

/// ガードレールの検査結果1件（ipc.md §4.22）。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FindingDto {
    /// `G3` / `G4` / `G5`。
    pub guard: String,
    /// 機械が読むコード（`escape_keys_missing` / `no_way_back` / `forbidden_keycode` / `too_many_changes`）。
    pub code: String,
    /// 人が読む説明（直し方つき）。
    pub message: String,
    /// この呼び出し元では書き込みを止めるか。`false` は警告だけ。
    pub blocking: bool,
}

/// `keymap.apply` の検査の結果（ipc.md §4.22）。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct GuardReport {
    pub findings: Vec<FindingDto>,
    /// 止める検査（`blocking`）が1件でもあるか。
    pub blocked: bool,
    /// この呼び出し元だと、書く前にデスクトップでの承認が要るか。
    pub approval_required: bool,
    pub changed_count: u32,
    /// G5 の上限。
    pub max_changes: u32,
}

/// 承認待ちの1件（ipc.md §4.23。`approval.created` の data も同じ）。
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PendingDto {
    pub id: String,
    /// 登録した時刻（RFC 3339、UTC）。
    pub at: String,
    /// 期限（RFC 3339、UTC）。過ぎたら却下扱い。
    pub expires_at: String,
    /// 期限までの残り秒数（このメッセージを作った時点）。
    pub expires_in_secs: u32,
    pub source: HistorySource,
    /// 呼び出し元が打った要求の名前（`keymap.apply` / `history.redo_now`）。
    pub method: String,
    /// CLI が付けた説明（`keymap apply km.yaml` など）。
    pub command: String,
    pub summary: String,
    pub keyboard_uid: String,
    pub changed_count: u32,
    /// 変わるキー（全部。キーマップに重ねて見せる）。
    pub changes: Vec<KeyDiff>,
    pub findings: Vec<FindingDto>,
    /// マクロの承認待ちのときだけ（§4.35）。`macro` は Rust の予約語なので JSON 上の名前だけ変える。
    /// `Box` は、大きい中身を別の場所（ヒープ）に置いて `PendingDto` 自体を小さく保つため。
    #[serde(default, rename = "macro", skip_serializing_if = "Option::is_none")]
    pub macro_review: Option<Box<MacroReview>>,
}

/// §4.23 `approval.list` の result。
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ApprovalListResult {
    pub pending: Vec<PendingDto>,
}

/// `{id}` だけの params（§4.24 `approval.approve`・§4.25 `approval.reject`）。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ApprovalIdParams {
    pub id: String,
}

/// 承認の結末。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ApprovalOutcome {
    Approved,
    Rejected,
    Expired,
    /// 承認したが書けなかった（実機が変わっていた・通信エラー・呼び出し元が切れた）。
    Failed,
}

/// §4.24・§4.25 の result と §5.10 `approval.resolved` の data。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ApprovalResolved {
    pub id: String,
    pub outcome: ApprovalOutcome,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub message: Option<String>,
}

/// §4.41 `no_wait` の要求が承認待ちに入ったときの result（**まだ何も書いていない**）。
///
/// 通常の成功結果には `queued` というキーが無いので、これがあるかどうかで見分ける。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct QueuedResult {
    pub queued: Queued,
}

/// [`QueuedResult`] の中身。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Queued {
    pub approval_id: String,
    /// 期限までの秒数。
    pub expires_in_secs: u32,
}

/// §4.42 `approval.status` の `state`。`pending` 以外は [`ApprovalOutcome`] と同じ。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ApprovalState {
    Pending,
    Approved,
    Rejected,
    Expired,
    Failed,
}

impl From<ApprovalOutcome> for ApprovalState {
    fn from(outcome: ApprovalOutcome) -> Self {
        match outcome {
            ApprovalOutcome::Approved => Self::Approved,
            ApprovalOutcome::Rejected => Self::Rejected,
            ApprovalOutcome::Expired => Self::Expired,
            ApprovalOutcome::Failed => Self::Failed,
        }
    }
}

/// §4.42 `approval.status` の result。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ApprovalStatusResult {
    pub id: String,
    pub state: ApprovalState,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub message: Option<String>,
    /// `pending` のときだけ。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub expires_in_secs: Option<u32>,
}

/// §4.26 `history.undo_now` / `history.redo_now` の result。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HistoryWriteResult {
    pub cursor: u64,
    pub changes: Vec<crate::message::SetKeyResult>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub approval_id: Option<String>,
}

/// §4.27 `audit.list` の params。
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct AuditListParams {
    /// 新しい方から数えた件数（既定 100、最大 1000）。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub limit: Option<u32>,
    /// この時刻（RFC 3339）以降だけ。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub since: Option<String>,
}

/// §4.27 `audit.list` の result。**古い順**。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AuditListResult {
    pub entries: Vec<AuditEntry>,
}

/// 監査ログの結末（`result`）。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum AuditResult {
    /// 書いた。
    Ok,
    /// 承認で却下された。
    Rejected,
    /// ガードレールに止められた。
    Blocked,
    /// 失敗した（衝突・通信エラーなど）。
    Failed,
    /// 承認待ちの期限が切れた。
    Expired,
}

/// 承認の有無（`approval`）。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum AuditApproval {
    /// 要らなかった（GUI・対話的な CLI・非対話の Undo）。
    NotRequired,
    Approved,
    Rejected,
    Expired,
}

/// 監査ログの1行（ipc.md §4.27・`audit.jsonl`）。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AuditEntry {
    pub at: String,
    pub caller: HistorySource,
    /// `keymap.apply` / `keymap.set_key` / `history.undo_now` / `macro.apply` など。
    pub command: String,
    /// 人が読む要約。
    pub summary: String,
    pub result: AuditResult,
    pub approval: AuditApproval,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub approval_id: Option<String>,
    /// 書いた結果の履歴の項目 ID（G6）。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub history_id: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub error_code: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub keyboard_uid: Option<String>,
    pub changed_count: u32,
    /// 変わったキー（先頭 [`AUDIT_CHANGES_MAX`] 件まで）。
    pub changes: Vec<KeyDiff>,
}

/// 監査ログ1行に入れる差分の上限（ログが膨らまないように）。
pub const AUDIT_CHANGES_MAX: usize = 64;

/// `guardrail_blocked` のときの `error.data`（ipc.md §4.22）。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct GuardrailData {
    pub findings: Vec<FindingDto>,
}
