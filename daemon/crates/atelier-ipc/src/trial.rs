//! 試し打ちの DTO（ipc.md §4.38〜§4.40・§5.12〜§5.14）。
//!
//! 形の正は `protocol/ipc.md`。`message.rs` から `pub use` している。

use serde::{Deserialize, Serialize};

/// 指定できる秒数の下限・上限と、CLI が秒数を省いたときの値。
pub const TRIAL_MIN_SECS: u32 = 5;
pub const TRIAL_MAX_SECS: u32 = 600;
pub const TRIAL_DEFAULT_SECS: u32 = 60;

/// 今の試し打ち（§4.38。`trial.started` の data も同じ）。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TrialStatus {
    pub keyboard_uid: String,
    pub seconds: u32,
    /// 残り秒数。`0` は期限が切れて復帰を待っている。
    pub remaining_secs: u32,
    pub changed_count: u32,
}

/// §4.38 `trial.get` の result。
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct TrialGetResult {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub trial: Option<TrialStatus>,
}

/// §4.39・§4.40 の result と §5.13・§5.14 の data。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TrialEnded {
    pub keyboard_uid: String,
    pub changed_count: u32,
    /// 外で変えられていたので戻さなかったキーの数。
    #[serde(default)]
    pub skipped_count: u32,
}

/// 試し打ち中に書き込みを断るときの `error.data`。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TrialActiveData {
    pub trial_active: bool,
    pub remaining_secs: u32,
}
