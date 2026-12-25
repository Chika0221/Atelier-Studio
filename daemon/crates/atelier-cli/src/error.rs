//! CLI のエラーと終了コード（上位仕様 7.7.3.2）。エラーは常に `code` / `message` / `hint` の3つ。

use atelier_ipc::message::{ErrorBody, ErrorCode};
use serde_json::Value;

/// 終了コード。
pub mod exit {
    pub const OK: i32 = 0;
    pub const OTHER: i32 = 1;
    pub const USAGE: i32 = 2;
    pub const DAEMON_UNREACHABLE: i32 = 3;
    pub const NO_KEYBOARD: i32 = 4;
    pub const VIAL_MODE: i32 = 5;
    pub const REJECTED: i32 = 6;
    pub const TIMEOUT: i32 = 7;
    pub const GUARDRAIL: i32 = 8;
    pub const CONFLICT: i32 = 9;
}

/// 人にもエージェントにも読めるエラー。
#[derive(Debug, Clone, PartialEq)]
pub struct CliError {
    /// `VIAL_MODE` のような大文字の短いコード。
    pub code: &'static str,
    pub message: String,
    /// 次に何をすれば直るか。
    pub hint: String,
    pub exit: i32,
    /// 機械が読む補足（ガードレールの検査結果・衝突したキーなど）。
    pub details: Option<Value>,
}

impl CliError {
    pub fn new(code: &'static str, exit: i32, message: impl Into<String>, hint: impl Into<String>) -> Self {
        Self {
            code,
            message: message.into(),
            hint: hint.into(),
            exit,
            details: None,
        }
    }

    pub fn with_details(mut self, details: Value) -> Self {
        self.details = Some(details);
        self
    }

    /// 引数・ファイルの誤り（終了コード 2）。
    pub fn usage(code: &'static str, message: impl Into<String>, hint: impl Into<String>) -> Self {
        Self::new(code, exit::USAGE, message, hint)
    }

    pub fn unreachable(message: impl Into<String>) -> Self {
        Self::new(
            "DAEMON_UNREACHABLE",
            exit::DAEMON_UNREACHABLE,
            message,
            "デーモン（atelier-daemon）を起動してから、もう一度実行してください",
        )
    }
}

impl From<ErrorBody> for CliError {
    /// デーモンのエラーを CLI のエラー（コード・ヒント・終了コード）に直す。
    fn from(e: ErrorBody) -> Self {
        let msg = e.message.clone();
        let details = e.data.clone();
        // 試し打ち中の書き込みは `conflict` + `data.trial_active` で届く（ipc.md §4.38）
        let trial_active = details
            .as_ref()
            .and_then(|d| d.get("trial_active"))
            .and_then(Value::as_bool)
            .unwrap_or(false);
        let err = match e.code {
            ErrorCode::Conflict if trial_active => Self::new(
                "TRIAL_ACTIVE",
                exit::CONFLICT,
                msg,
                "ユーザーが試し打ちをしています。［維持］か［今すぐ戻す］を押してもらうか、期限が切れるのを待ってください（`atelier status` で残り秒数。すぐ戻すなら `atelier undo`）",
            ),
            ErrorCode::NotConnected => Self::new(
                "NO_KEYBOARD",
                exit::NO_KEYBOARD,
                msg,
                "キーボードを接続してください。繋がっているのに出るときは `atelier status` で原因を確認してください",
            ),
            ErrorCode::VialModeActive => Self::new(
                "VIAL_MODE",
                exit::VIAL_MODE,
                msg,
                "Vial を閉じてから `atelier vial-mode off` を実行してください",
            ),
            ErrorCode::ApprovalRejected => Self::new(
                "APPROVAL_REJECTED",
                exit::REJECTED,
                msg,
                "却下されました。勝手にやり直さず、理由をユーザーに確認してください",
            ),
            ErrorCode::ApprovalTimeout => Self::new(
                "APPROVAL_TIMEOUT",
                exit::TIMEOUT,
                msg,
                "承認が間に合いませんでした。ユーザーに承認を頼んでから、もう一度実行してください（--timeout で待ち時間を延ばせます）",
            ),
            ErrorCode::GuardrailBlocked => Self::new(
                "GUARDRAIL_BLOCKED",
                exit::GUARDRAIL,
                msg,
                "details.findings の message に従って案を直してください（`atelier keymap diff` で事前に確かめられます）",
            ),
            ErrorCode::ForbiddenKeycode => Self::new(
                "FORBIDDEN_KEYCODE",
                exit::GUARDRAIL,
                msg,
                "そのキーコードはこのアプリからは書けません。別のキーコードにしてください",
            ),
            ErrorCode::Conflict => Self::new(
                "CONFLICT",
                exit::CONFLICT,
                msg,
                "export した後に実機が変わっています。`atelier keymap export` からやり直してください",
            ),
            ErrorCode::InvalidParams => Self::usage(
                "INVALID_ARGS",
                msg,
                "指定した位置・値を確かめてください（`atelier guide` に座標の読み方があります）",
            ),
            ErrorCode::NotFound => Self::new(
                "NOT_FOUND",
                exit::OTHER,
                msg,
                "対象が無い、または期限切れです。`atelier history` などで確かめてください",
            ),
            ErrorCode::PermissionDenied => Self::new(
                "PERMISSION_DENIED",
                exit::OTHER,
                msg,
                "この操作は CLI からはできません。設定 GUI から操作してください",
            ),
            ErrorCode::ApprovalRequired | ErrorCode::HashMismatch => Self::new(
                "NOT_APPROVED",
                exit::OTHER,
                msg,
                "承認されていないものは実行できません。内容を確かめて、設定 GUI か `atelier macro apply` で承認を受けてください",
            ),
            ErrorCode::DeviceError | ErrorCode::VerifyFailed => Self::new(
                "DEVICE_ERROR",
                exit::OTHER,
                msg,
                "キーボードとの通信に失敗しました。接続を確かめて `atelier keymap export` で今の状態を読み直してください",
            ),
            ErrorCode::Unauthorized | ErrorCode::VersionMismatch => Self::new(
                "DAEMON_UNREACHABLE",
                exit::DAEMON_UNREACHABLE,
                msg,
                "デーモンを再起動してください（古いバージョンが動いているかもしれません）",
            ),
            _ => Self::new(
                "ERROR",
                exit::OTHER,
                msg,
                "`atelier status` と `atelier log` で状況を確かめてください",
            ),
        };
        match details {
            Some(d) => err.with_details(d),
            None => err,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn exit_of(code: ErrorCode) -> i32 {
        CliError::from(ErrorBody::new(code, "m")).exit
    }

    #[test]
    fn exit_codes_follow_the_spec() {
        assert_eq!(exit_of(ErrorCode::NotConnected), 4);
        assert_eq!(exit_of(ErrorCode::VialModeActive), 5);
        assert_eq!(exit_of(ErrorCode::ApprovalRejected), 6);
        assert_eq!(exit_of(ErrorCode::ApprovalTimeout), 7);
        assert_eq!(exit_of(ErrorCode::GuardrailBlocked), 8);
        assert_eq!(exit_of(ErrorCode::ForbiddenKeycode), 8);
        assert_eq!(exit_of(ErrorCode::Conflict), 9);
        assert_eq!(exit_of(ErrorCode::InvalidParams), 2);
        assert_eq!(exit_of(ErrorCode::Internal), 1);
        assert!(
            !CliError::from(ErrorBody::new(ErrorCode::Conflict, "m"))
                .hint
                .is_empty()
        );
    }

    #[test]
    fn details_are_kept() {
        let e =
            ErrorBody::new(ErrorCode::GuardrailBlocked, "m").with_data(&serde_json::json!({"findings": []}));
        assert!(CliError::from(e).details.is_some());
    }
}
