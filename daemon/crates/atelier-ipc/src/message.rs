//! IPC のメッセージ（要求・応答・イベント）と、GUI に見せる型（DTO）。
//!
//! 形の正は `protocol/ipc.md`。ここを変えるときは ipc.md → fixtures → この型 → Dart の順。
//! core の型はここに出さず、デーモン側で DTO に詰め替える（docs/directory-structure.md §3.1）。
//!
//! 未知のキーは無視する（serde の既定。`deny_unknown_fields` は付けない）。

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

pub use crate::agent::*;
pub use crate::audio::*;
pub use crate::bundle::*;
pub use crate::history::*;
pub use crate::macro_approval::*;
pub use crate::macros::*;
pub use crate::trial::*;

// ---------------------------------------------------------------------------
// エラー
// ---------------------------------------------------------------------------

/// エラーコード（ipc.md §6）。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ErrorCode {
    Unauthorized,
    VersionMismatch,
    UnknownMethod,
    InvalidParams,
    VialModeActive,
    NotConnected,
    DeviceError,
    Conflict,
    ForbiddenKeycode,
    VerifyFailed,
    Internal,
    // 2026-12-19 追加（マクロ・ユーザー定義アクション）
    NotFound,
    InvalidDefinition,
    PlanExpired,
    ApprovalRequired,
    HashMismatch,
    Unsupported,
    PermissionDenied,
    ExecutionFailed,
    Timeout,
    // 2026-12-19 追加（CLI・AI エージェント連携）
    ApprovalRejected,
    ApprovalTimeout,
    GuardrailBlocked,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ErrorBody {
    pub code: ErrorCode,
    pub message: String,
    /// 任意の補足（ipc.md §6、2026-12-19 追加）。中身は要求ごとに決める（[`ApplyConflictData`] など）。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub data: Option<Value>,
}

impl ErrorBody {
    pub fn new(code: ErrorCode, message: impl Into<String>) -> Self {
        Self {
            code,
            message: message.into(),
            data: None,
        }
    }

    /// `data` を付ける。
    pub fn with_data<T: Serialize>(mut self, data: &T) -> Self {
        self.data = Some(serde_json::to_value(data).expect("serialize"));
        self
    }
}

// ---------------------------------------------------------------------------
// 要求の params / 応答の result
// ---------------------------------------------------------------------------

/// §4.1 `hello` の params。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HelloParams {
    pub token: String,
    pub protocol_version: u32,
    pub client: String,
    /// 呼び出し元の種類（2026-12-19 追加。省略は `gui`）。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub kind: Option<ClientKind>,
    /// 標準入力が TTY か（CLI だけ。2026-12-19 追加）。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub interactive: Option<bool>,
    /// 環境変数 `ATELIER_AGENT_SESSION=1` があるか（CLI だけ。2026-12-19 追加）。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub agent_session: Option<bool>,
}

impl HelloParams {
    /// 申告から呼び出し元を作る。
    pub fn caller(&self) -> Caller {
        Caller {
            kind: self.kind.unwrap_or_default(),
            interactive: self.interactive.unwrap_or(false),
            agent_session: self.agent_session.unwrap_or(false),
        }
    }
}

/// §4.1 `hello` の result。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HelloResult {
    pub protocol_version: u32,
    pub daemon_version: String,
}

/// §4.2 の Check の `status`。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CheckStatus {
    Ok,
    Error,
    NotApplicable,
}

/// §4.2 Check。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Check {
    pub status: CheckStatus,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub code: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub message: Option<String>,
}

impl Check {
    pub fn ok() -> Self {
        Self {
            status: CheckStatus::Ok,
            code: None,
            message: None,
        }
    }
    pub fn not_applicable() -> Self {
        Self {
            status: CheckStatus::NotApplicable,
            code: None,
            message: None,
        }
    }
    pub fn error(code: &str, message: impl Into<String>) -> Self {
        Self {
            status: CheckStatus::Error,
            code: Some(code.into()),
            message: Some(message.into()),
        }
    }
}

/// §4.2 `diagnostics.get` の result（§5.2 の data も同じ）。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Diagnostics {
    pub hid: Check,
    pub audio: Check,
    pub udev: Check,
    /// マクロのキー送信用 `/dev/uinput`（2026-12-19 追加。古いデーモンは送らない）。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub uinput: Option<Check>,
}

/// §4.3 `vial_mode.get` の result（§4.3.1 の params / result、§5.1 の data も同じ）。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct VialMode {
    pub active: bool,
}

/// §4.4 の `status`。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum KeyboardState {
    Connected,
    NotFound,
    PermissionDenied,
    Unsupported,
    Error,
    /// Vialモードのためデーモンが手放している（2026-12-24 追加）。
    ClosedByVialMode,
}

/// §4.4 Keyboard。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct KeyboardInfo {
    pub name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub manufacturer: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub product: Option<String>,
    pub vendor_id: u16,
    pub product_id: u16,
    pub path: String,
    pub via_protocol: u16,
    pub vial_protocol: u32,
    pub keyboard_uid: String,
}

/// §4.4 `keyboard.get` の result（§5.3 の data も同じ）。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct KeyboardStatus {
    pub status: KeyboardState,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub message: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub keyboard: Option<KeyboardInfo>,
}

/// §4.5 Key。
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct KeyDto {
    pub row: u8,
    pub col: u8,
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
    pub r: f64,
    pub rx: f64,
    pub ry: f64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub layout_index: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub layout_option: Option<u32>,
}

/// §4.5 Label。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LabelDto {
    pub name: String,
    pub options: Vec<String>,
}

/// §4.5 Layout。
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct LayoutDto {
    pub keys: Vec<KeyDto>,
    pub labels: Vec<LabelDto>,
    pub choices: Vec<u32>,
}

/// §4.5 `keymap.get` の result。
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct KeymapResult {
    pub layers: u8,
    pub rows: u8,
    pub cols: u8,
    pub keycode_version: u8,
    pub layout: LayoutDto,
    pub keymap: Vec<Vec<Vec<u16>>>,
    /// キーマップ全体のハッシュ（2026-12-19 追加。`keymap.apply` の `base_revision` に渡す）。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub revision: Option<String>,
}

/// §4.6 `keymap.set_key` の params。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct SetKeyParams {
    pub layer: u8,
    pub row: u8,
    pub col: u8,
    pub keycode: u16,
    pub expected: u16,
}

/// §4.6 `keymap.set_key` の result。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct SetKeyResult {
    pub layer: u8,
    pub row: u8,
    pub col: u8,
    pub before: u16,
    pub after: u16,
    pub written: bool,
}

/// §4.7 Change（`keymap.apply` の1キーぶん）。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct ApplyChange {
    pub layer: u8,
    pub row: u8,
    pub col: u8,
    pub keycode: u16,
    pub expected: u16,
}

/// §4.7 `keymap.apply` の params。
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct ApplyParams {
    pub changes: Vec<ApplyChange>,
    /// この下書きが履歴のどの位置を開いたものか（§4.21 の `cursor`。2026-12-19 追加）。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub history_goto: Option<u64>,
    /// `true` なら何も書かず、書いたらどうなるかとガードレールの結果だけを返す（2026-12-19 追加。§4.22）。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub dry_run: Option<bool>,
    /// 読んだ時点のキーマップの revision（`keymap.get` の `revision`）。今の実機と違えば `conflict`（2026-12-19 追加）。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub base_revision: Option<String>,
    /// CLI が付ける説明（監査ログ・承認画面用。`keymap apply km.yaml` など。2026-12-19 追加）。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub command: Option<String>,
    /// 非対話のときの承認待ちの上限秒数（既定 120、最大 600。2026-12-19 追加）。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub wait_secs: Option<u32>,
    /// 試し打ちにする秒数（5〜600。2026-12-25 追加。§4.38）。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub trial_secs: Option<u32>,
    /// 承認を待たずに、承認待ちの ID だけを返してもらう（§4.41。2026-12-28 追加）。
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub no_wait: bool,
}

/// §4.7 `keymap.apply` の result。各要素の形は §4.6 の result と同じ。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ApplyResult {
    pub changes: Vec<SetKeyResult>,
    /// `dry_run` で呼んだときだけ `true`（2026-12-19 追加）。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub dry_run: Option<bool>,
    /// ガードレールの結果。CLI・エージェントからの呼び出しにだけ付く（2026-12-19 追加）。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub guard: Option<GuardReport>,
    /// 承認を経て書いたときの承認 ID（2026-12-19 追加）。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub approval_id: Option<String>,
    /// 履歴の項目 ID（書いたとき。2026-12-19 追加）。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub history_id: Option<u64>,
    /// 試し打ちを始めたときだけ（2026-12-25 追加）。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub trial: Option<TrialStatus>,
}

/// キーの位置（§4.7 の `failed` など）。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct KeyLocation {
    pub layer: u8,
    pub row: u8,
    pub col: u8,
}

/// §4.7 Conflict（食い違ったキー1個）。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct KeyConflict {
    pub layer: u8,
    pub row: u8,
    pub col: u8,
    pub expected: u16,
    pub actual: u16,
}

/// §4.7 `conflict` のときの `error.data`。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ApplyConflictData {
    pub conflicts: Vec<KeyConflict>,
}

/// §4.7 途中で止まったとき（`verify_failed` / `device_error`）の `error.data`。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ApplyPartialData {
    pub applied: Vec<SetKeyResult>,
    pub failed: KeyLocation,
}

/// §5.4 `keymap.changed` の data。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct KeyChanged {
    pub layer: u8,
    pub row: u8,
    pub col: u8,
    pub keycode: u16,
}

/// 説明（`command`）と待ち時間だけを持つ params（§4.26 `history.undo_now` / `history.redo_now`）。
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct CommandParams {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub command: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub wait_secs: Option<u32>,
    /// 承認を待たずに、承認待ちの ID だけを返してもらう（§4.41。2026-12-28 追加）。
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub no_wait: bool,
}

// ---------------------------------------------------------------------------
// 要求
// ---------------------------------------------------------------------------

pub const METHOD_HELLO: &str = "hello";
pub const METHOD_DIAGNOSTICS_GET: &str = "diagnostics.get";
pub const METHOD_VIAL_MODE_GET: &str = "vial_mode.get";
pub const METHOD_VIAL_MODE_SET: &str = "vial_mode.set";
pub const METHOD_KEYBOARD_GET: &str = "keyboard.get";
pub const METHOD_KEYMAP_GET: &str = "keymap.get";
pub const METHOD_KEYMAP_SET_KEY: &str = "keymap.set_key";
pub const METHOD_KEYMAP_APPLY: &str = "keymap.apply";
pub const METHOD_MACRO_LIST: &str = "macro.list";
pub const METHOD_MACRO_GET: &str = "macro.get";
pub const METHOD_MACRO_PLAN: &str = "macro.plan";
pub const METHOD_MACRO_APPLY: &str = "macro.apply";
pub const METHOD_MACRO_TEST: &str = "macro.test";
pub const METHOD_ACTION_LIST: &str = "action.list";
pub const METHOD_ACTION_GET: &str = "action.get";
pub const METHOD_ACTION_PLAN: &str = "action.plan";
pub const METHOD_ACTION_APPLY: &str = "action.apply";
pub const METHOD_HISTORY_LIST: &str = "history.list";
pub const METHOD_HISTORY_GET: &str = "history.get";
pub const METHOD_HISTORY_UNDO: &str = "history.undo";
pub const METHOD_HISTORY_REDO: &str = "history.redo";
pub const METHOD_HISTORY_GOTO: &str = "history.goto";
pub const METHOD_HISTORY_UNDO_NOW: &str = "history.undo_now";
pub const METHOD_HISTORY_REDO_NOW: &str = "history.redo_now";
pub const METHOD_APPROVAL_LIST: &str = "approval.list";
pub const METHOD_APPROVAL_APPROVE: &str = "approval.approve";
pub const METHOD_APPROVAL_REJECT: &str = "approval.reject";
pub const METHOD_APPROVAL_STATUS: &str = "approval.status";
pub const METHOD_AUDIT_LIST: &str = "audit.list";
pub const METHOD_BUNDLE_EXPORT: &str = "bundle.export";
pub const METHOD_BUNDLE_INSPECT: &str = "bundle.inspect";
pub const METHOD_BUNDLE_IMPORT: &str = "bundle.import";
pub const METHOD_ACTION_CREATE: &str = "action.create";
// アプリ別音量（§4.32〜§4.34）
pub const METHOD_AUDIO_LIST: &str = "audio.list";
pub const METHOD_AUDIO_SET_VOLUME: &str = "audio.set_volume";
pub const METHOD_AUDIO_SET_MUTE: &str = "audio.set_mute";
// 承認を待つマクロの要求（§4.35〜§4.37）
pub const METHOD_MACRO_REQUEST_APPLY: &str = "macro.request_apply";
pub const METHOD_MACRO_REQUEST_TEST: &str = "macro.request_test";
pub const METHOD_APPROVAL_APPROVE_MACRO: &str = "approval.approve_macro";

// 試し打ち（§4.38〜§4.40）
pub const METHOD_TRIAL_GET: &str = "trial.get";
pub const METHOD_TRIAL_KEEP: &str = "trial.keep";
pub const METHOD_TRIAL_REVERT: &str = "trial.revert";

/// 要求（§4）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Request {
    Hello(HelloParams),
    DiagnosticsGet,
    VialModeGet,
    VialModeSet(VialMode),
    KeyboardGet,
    KeymapGet,
    KeymapSetKey(SetKeyParams),
    KeymapApply(ApplyParams),
    MacroList,
    MacroGet(IdParams),
    MacroPlan(MacroPlanParams),
    MacroApply(PlanIdParams),
    MacroTest(IdParams),
    ActionList,
    ActionGet(IdParams),
    ActionPlan(ActionPlanParams),
    ActionApply(PlanIdParams),
    HistoryList,
    HistoryGet(HistoryIdParams),
    HistoryUndo,
    HistoryRedo,
    HistoryGoto(HistoryIdParams),
    HistoryUndoNow(CommandParams),
    HistoryRedoNow(CommandParams),
    ApprovalList,
    ApprovalApprove(ApprovalIdParams),
    ApprovalReject(ApprovalIdParams),
    ApprovalStatus(ApprovalIdParams),
    AuditList(AuditListParams),
    BundleExport(BundleExportParams),
    BundleInspect(BundlePackParams),
    BundleImport(BundleImportParams),
    ActionCreate(ActionCreateParams),
    // アプリ別音量
    AudioList,
    AudioSetVolume(AudioSetVolumeParams),
    AudioSetMute(AudioSetMuteParams),
    // 承認を待つマクロの要求（§4.35〜§4.37）
    MacroRequestApply(MacroRequestApplyParams),
    MacroRequestTest(MacroRequestTestParams),
    ApprovalApproveMacro(ApproveMacroParams),
    // 試し打ち
    TrialGet,
    TrialKeep,
    TrialRevert,
}

impl Request {
    pub fn method(&self) -> &'static str {
        match self {
            Self::Hello(_) => METHOD_HELLO,
            Self::DiagnosticsGet => METHOD_DIAGNOSTICS_GET,
            Self::VialModeGet => METHOD_VIAL_MODE_GET,
            Self::VialModeSet(_) => METHOD_VIAL_MODE_SET,
            Self::KeyboardGet => METHOD_KEYBOARD_GET,
            Self::KeymapGet => METHOD_KEYMAP_GET,
            Self::KeymapSetKey(_) => METHOD_KEYMAP_SET_KEY,
            Self::KeymapApply(_) => METHOD_KEYMAP_APPLY,
            Self::MacroList => METHOD_MACRO_LIST,
            Self::MacroGet(_) => METHOD_MACRO_GET,
            Self::MacroPlan(_) => METHOD_MACRO_PLAN,
            Self::MacroApply(_) => METHOD_MACRO_APPLY,
            Self::MacroTest(_) => METHOD_MACRO_TEST,
            Self::ActionList => METHOD_ACTION_LIST,
            Self::ActionGet(_) => METHOD_ACTION_GET,
            Self::ActionPlan(_) => METHOD_ACTION_PLAN,
            Self::ActionApply(_) => METHOD_ACTION_APPLY,
            Self::HistoryList => METHOD_HISTORY_LIST,
            Self::HistoryGet(_) => METHOD_HISTORY_GET,
            Self::HistoryUndo => METHOD_HISTORY_UNDO,
            Self::HistoryRedo => METHOD_HISTORY_REDO,
            Self::HistoryGoto(_) => METHOD_HISTORY_GOTO,
            Self::HistoryUndoNow(_) => METHOD_HISTORY_UNDO_NOW,
            Self::HistoryRedoNow(_) => METHOD_HISTORY_REDO_NOW,
            Self::ApprovalList => METHOD_APPROVAL_LIST,
            Self::ApprovalApprove(_) => METHOD_APPROVAL_APPROVE,
            Self::ApprovalReject(_) => METHOD_APPROVAL_REJECT,
            Self::ApprovalStatus(_) => METHOD_APPROVAL_STATUS,
            Self::AuditList(_) => METHOD_AUDIT_LIST,
            Self::BundleExport(_) => METHOD_BUNDLE_EXPORT,
            Self::BundleInspect(_) => METHOD_BUNDLE_INSPECT,
            Self::BundleImport(_) => METHOD_BUNDLE_IMPORT,
            Self::ActionCreate(_) => METHOD_ACTION_CREATE,
            Self::AudioList => METHOD_AUDIO_LIST,
            Self::AudioSetVolume(_) => METHOD_AUDIO_SET_VOLUME,
            Self::AudioSetMute(_) => METHOD_AUDIO_SET_MUTE,
            Self::MacroRequestApply(_) => METHOD_MACRO_REQUEST_APPLY,
            Self::MacroRequestTest(_) => METHOD_MACRO_REQUEST_TEST,
            Self::ApprovalApproveMacro(_) => METHOD_APPROVAL_APPROVE_MACRO,
            Self::TrialGet => METHOD_TRIAL_GET,
            Self::TrialKeep => METHOD_TRIAL_KEEP,
            Self::TrialRevert => METHOD_TRIAL_REVERT,
        }
    }

    fn params(&self) -> Value {
        match self {
            Self::Hello(p) => serde_json::to_value(p).expect("serialize"),
            Self::VialModeSet(p) => serde_json::to_value(p).expect("serialize"),
            Self::KeymapSetKey(p) => serde_json::to_value(p).expect("serialize"),
            Self::KeymapApply(p) => serde_json::to_value(p).expect("serialize"),
            Self::MacroGet(p) | Self::MacroTest(p) | Self::ActionGet(p) => {
                serde_json::to_value(p).expect("serialize")
            }
            Self::MacroPlan(p) => serde_json::to_value(p).expect("serialize"),
            Self::MacroApply(p) | Self::ActionApply(p) => serde_json::to_value(p).expect("serialize"),
            Self::ActionPlan(p) => serde_json::to_value(p).expect("serialize"),
            Self::HistoryGet(p) | Self::HistoryGoto(p) => serde_json::to_value(p).expect("serialize"),
            Self::HistoryUndoNow(p) | Self::HistoryRedoNow(p) => serde_json::to_value(p).expect("serialize"),
            Self::ApprovalApprove(p) | Self::ApprovalReject(p) | Self::ApprovalStatus(p) => {
                serde_json::to_value(p).expect("serialize")
            }
            Self::AuditList(p) => serde_json::to_value(p).expect("serialize"),
            Self::BundleExport(p) => serde_json::to_value(p).expect("serialize"),
            Self::BundleInspect(p) => serde_json::to_value(p).expect("serialize"),
            Self::BundleImport(p) => serde_json::to_value(p).expect("serialize"),
            Self::ActionCreate(p) => serde_json::to_value(p).expect("serialize"),
            Self::AudioSetVolume(p) => serde_json::to_value(p).expect("serialize"),
            Self::AudioSetMute(p) => serde_json::to_value(p).expect("serialize"),
            Self::MacroRequestApply(p) => serde_json::to_value(p).expect("serialize"),
            Self::MacroRequestTest(p) => serde_json::to_value(p).expect("serialize"),
            Self::ApprovalApproveMacro(p) => serde_json::to_value(p).expect("serialize"),
            _ => Value::Object(Map::new()),
        }
    }

    /// method と params から作る。
    pub fn from_parts(method: &str, params: Value) -> Result<Self, ErrorBody> {
        fn parse<T: serde::de::DeserializeOwned>(params: Value) -> Result<T, ErrorBody> {
            serde_json::from_value(params)
                .map_err(|e| ErrorBody::new(ErrorCode::InvalidParams, e.to_string()))
        }
        Ok(match method {
            METHOD_HELLO => Self::Hello(parse(params)?),
            METHOD_DIAGNOSTICS_GET => Self::DiagnosticsGet,
            METHOD_VIAL_MODE_GET => Self::VialModeGet,
            METHOD_VIAL_MODE_SET => Self::VialModeSet(parse(params)?),
            METHOD_KEYBOARD_GET => Self::KeyboardGet,
            METHOD_KEYMAP_GET => Self::KeymapGet,
            METHOD_KEYMAP_SET_KEY => Self::KeymapSetKey(parse(params)?),
            METHOD_KEYMAP_APPLY => Self::KeymapApply(parse(params)?),
            METHOD_MACRO_LIST => Self::MacroList,
            METHOD_MACRO_GET => Self::MacroGet(parse(params)?),
            METHOD_MACRO_PLAN => Self::MacroPlan(parse(params)?),
            METHOD_MACRO_APPLY => Self::MacroApply(parse(params)?),
            METHOD_MACRO_TEST => Self::MacroTest(parse(params)?),
            METHOD_ACTION_LIST => Self::ActionList,
            METHOD_ACTION_GET => Self::ActionGet(parse(params)?),
            METHOD_ACTION_PLAN => Self::ActionPlan(parse(params)?),
            METHOD_ACTION_APPLY => Self::ActionApply(parse(params)?),
            METHOD_HISTORY_LIST => Self::HistoryList,
            METHOD_HISTORY_GET => Self::HistoryGet(parse(params)?),
            METHOD_HISTORY_UNDO => Self::HistoryUndo,
            METHOD_HISTORY_REDO => Self::HistoryRedo,
            METHOD_HISTORY_GOTO => Self::HistoryGoto(parse(params)?),
            METHOD_HISTORY_UNDO_NOW => Self::HistoryUndoNow(parse(params)?),
            METHOD_HISTORY_REDO_NOW => Self::HistoryRedoNow(parse(params)?),
            METHOD_APPROVAL_LIST => Self::ApprovalList,
            METHOD_APPROVAL_APPROVE => Self::ApprovalApprove(parse(params)?),
            METHOD_APPROVAL_REJECT => Self::ApprovalReject(parse(params)?),
            METHOD_APPROVAL_STATUS => Self::ApprovalStatus(parse(params)?),
            METHOD_AUDIT_LIST => Self::AuditList(parse(params)?),
            METHOD_BUNDLE_EXPORT => Self::BundleExport(parse(params)?),
            METHOD_BUNDLE_INSPECT => Self::BundleInspect(parse(params)?),
            METHOD_BUNDLE_IMPORT => Self::BundleImport(parse(params)?),
            METHOD_ACTION_CREATE => Self::ActionCreate(parse(params)?),
            METHOD_AUDIO_LIST => Self::AudioList,
            METHOD_AUDIO_SET_VOLUME => Self::AudioSetVolume(parse(params)?),
            METHOD_AUDIO_SET_MUTE => Self::AudioSetMute(parse(params)?),
            METHOD_MACRO_REQUEST_APPLY => Self::MacroRequestApply(parse(params)?),
            METHOD_MACRO_REQUEST_TEST => Self::MacroRequestTest(parse(params)?),
            METHOD_APPROVAL_APPROVE_MACRO => Self::ApprovalApproveMacro(parse(params)?),
            METHOD_TRIAL_GET => Self::TrialGet,
            METHOD_TRIAL_KEEP => Self::TrialKeep,
            METHOD_TRIAL_REVERT => Self::TrialRevert,
            other => {
                return Err(ErrorBody::new(
                    ErrorCode::UnknownMethod,
                    format!("unknown method: {other}"),
                ));
            }
        })
    }
}

/// 1 行の要求を解釈した結果。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DecodedRequest {
    Ok {
        id: u64,
        request: Request,
    },
    /// `id` は読めたが method / params が不正。この `id` でエラーを返す。
    Invalid {
        id: u64,
        error: ErrorBody,
    },
}

#[derive(Deserialize)]
struct RequestWire {
    id: u64,
    method: String,
    params: Value,
}

/// 要求を1行デコードする。`id` すら読めない行は `Err`（応答を返せないので捨てる）。
pub fn decode_request(line: &str) -> Result<DecodedRequest, serde_json::Error> {
    // まず id だけ読めるか
    let v: Value = serde_json::from_str(line)?;
    let wire: Result<RequestWire, _> = serde_json::from_value(v.clone());
    match wire {
        Ok(w) => Ok(match Request::from_parts(&w.method, w.params) {
            Ok(request) => DecodedRequest::Ok { id: w.id, request },
            Err(error) => DecodedRequest::Invalid { id: w.id, error },
        }),
        Err(e) => match v.get("id").and_then(Value::as_u64) {
            Some(id) => Ok(DecodedRequest::Invalid {
                id,
                error: ErrorBody::new(ErrorCode::InvalidParams, e.to_string()),
            }),
            None => Err(e),
        },
    }
}

/// 要求を1行にエンコードする（改行なし）。
pub fn encode_request(id: u64, request: &Request) -> String {
    json!({"id": id, "method": request.method(), "params": request.params()}).to_string()
}

// ---------------------------------------------------------------------------
// 応答
// ---------------------------------------------------------------------------

/// 応答（`result` か `error` のどちらか一方）。`result` の型は method ごとに違うので `Value` で持つ。
#[derive(Debug, Clone, PartialEq)]
pub struct Response {
    pub id: u64,
    pub outcome: Result<Value, ErrorBody>,
}

impl Response {
    pub fn ok<T: Serialize>(id: u64, result: &T) -> Self {
        Self {
            id,
            outcome: Ok(serde_json::to_value(result).expect("serialize")),
        }
    }
    pub fn err(id: u64, error: ErrorBody) -> Self {
        Self {
            id,
            outcome: Err(error),
        }
    }

    pub fn encode(&self) -> String {
        match &self.outcome {
            Ok(v) => json!({"id": self.id, "result": v}).to_string(),
            Err(e) => json!({"id": self.id, "error": e}).to_string(),
        }
    }

    pub fn decode(line: &str) -> Result<Self, String> {
        #[derive(Deserialize)]
        struct Wire {
            id: u64,
            #[serde(default)]
            result: Option<Value>,
            #[serde(default)]
            error: Option<ErrorBody>,
        }
        let w: Wire = serde_json::from_str(line).map_err(|e| e.to_string())?;
        match (w.result, w.error) {
            (Some(r), None) => Ok(Self {
                id: w.id,
                outcome: Ok(r),
            }),
            (None, Some(e)) => Ok(Self {
                id: w.id,
                outcome: Err(e),
            }),
            _ => Err("result と error のどちらか一方だけが必要です".into()),
        }
    }
}

// ---------------------------------------------------------------------------
// イベント
// ---------------------------------------------------------------------------

/// イベント（§5）。
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "event", content = "data")]
pub enum Event {
    #[serde(rename = "vial_mode.changed")]
    VialModeChanged(VialMode),
    #[serde(rename = "diagnostics.changed")]
    DiagnosticsChanged(Diagnostics),
    #[serde(rename = "keyboard.changed")]
    KeyboardChanged(KeyboardStatus),
    #[serde(rename = "keymap.changed")]
    KeymapChanged(KeyChanged),
    #[serde(rename = "macro.changed")]
    MacroChanged(MacroChanged),
    #[serde(rename = "macro.executed")]
    MacroExecuted(MacroExecuted),
    #[serde(rename = "action.changed")]
    ActionChanged(ActionChanged),
    #[serde(rename = "history.changed")]
    HistoryChanged(HistoryChanged),
    #[serde(rename = "approval.created")]
    ApprovalCreated(PendingDto),
    #[serde(rename = "approval.resolved")]
    ApprovalResolved(ApprovalResolved),
    #[serde(rename = "audio.changed")]
    AudioChanged(AudioState),
    #[serde(rename = "trial.started")]
    TrialStarted(TrialStatus),
    #[serde(rename = "trial.kept")]
    TrialKept(TrialEnded),
    #[serde(rename = "trial.reverted")]
    TrialReverted(TrialEnded),
}

impl Event {
    pub fn encode(&self) -> String {
        serde_json::to_string(self).expect("serialize")
    }
    pub fn decode(line: &str) -> Result<Self, serde_json::Error> {
        serde_json::from_str(line)
    }
}
