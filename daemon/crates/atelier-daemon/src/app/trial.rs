//! 試し打ち（ipc.md §4.38〜§4.40）。`App` の一部。
//!
//! 記録と期限は [`crate::trial::TrialService`]、ここはキーボードへの書き込み・履歴・監査ログ・イベントを扱う。

use std::time::Instant;

use atelier_ipc::message::{
    ApplyChange, ApplyParams, AuditResult, Caller, ErrorBody, ErrorCode, Event, HistorySource, KeyChanged,
    KeyDiff, SetKeyResult, TRIAL_MAX_SECS, TRIAL_MIN_SECS, TrialActiveData, TrialEnded, TrialStatus,
};

use super::App;
use crate::keymap_service;
use crate::trial::{TrialRecord, TrialService};

/// 試し打ちを元に戻すきっかけ。監査ログの `command` と出どころを決める。
#[derive(Debug, Clone, Copy)]
pub(super) enum RevertCause {
    /// 期限切れ・復帰待ちの再接続（デーモンが自分でする）。
    Timeout,
    /// 適用が途中で失敗した。
    Abort,
    /// ［今すぐ戻す］・Vialモードに入る前。
    Manual(Caller),
    /// `history.undo_now`（CLI の undo・トレイの［直前の変更を戻す］）。
    Undo(Caller),
}

impl RevertCause {
    fn command(self) -> &'static str {
        match self {
            Self::Timeout => "trial.timeout",
            Self::Abort | Self::Manual(_) => "trial.revert",
            Self::Undo(_) => "history.undo_now",
        }
    }

    fn source(self) -> HistorySource {
        match self {
            Self::Timeout | Self::Abort => HistorySource::Trial,
            Self::Manual(c) | Self::Undo(c) => c.source(),
        }
    }
}

fn no_trial() -> ErrorBody {
    ErrorBody::new(ErrorCode::NotFound, "試し打ちはしていません")
}

impl App {
    /// 試し打ちを使えるようにする（main で設定ディレクトリから読んで渡す）。
    pub fn with_trial(mut self, trial: TrialService) -> Self {
        self.trial = Some(trial);
        self
    }

    pub(super) fn trial_status(&self) -> Option<TrialStatus> {
        self.trial.as_ref().and_then(|t| t.status(Instant::now()))
    }

    /// 今繋がっているキーボードが、試し打ちの記録のキーボードか。
    pub(super) fn trial_on_connected(&self) -> bool {
        match (self.trial.as_ref().and_then(TrialService::record), &self.keyboard) {
            (Some(r), Some(kb)) => r.keyboard_uid == kb.uid_hex(),
            _ => false,
        }
    }

    /// 試し打ち中のキーボードへの書き込み（と履歴の移動）を断る。
    pub(super) fn check_trial_free(&self) -> Result<(), ErrorBody> {
        if !self.trial_on_connected() {
            return Ok(());
        }
        let secs = self
            .trial
            .as_ref()
            .map_or(0, |t| t.remaining_secs(Instant::now()));
        Err(ErrorBody::new(
            ErrorCode::Conflict,
            format!("試し打ち中です（残り {secs} 秒）。維持するか戻してから、もう一度実行してください"),
        )
        .with_data(&TrialActiveData {
            trial_active: true,
            remaining_secs: secs,
        }))
    }

    /// 新しい試し打ちを始められるか（秒数の範囲と、ほかの試し打ちが無いこと）。
    pub(super) fn check_trial_start(&self, secs: u32) -> Result<(), ErrorBody> {
        if !(TRIAL_MIN_SECS..=TRIAL_MAX_SECS).contains(&secs) {
            return Err(ErrorBody::new(
                ErrorCode::InvalidParams,
                format!("試し打ちの秒数は {TRIAL_MIN_SECS}〜{TRIAL_MAX_SECS} です（指定: {secs}）"),
            ));
        }
        let Some(trial) = &self.trial else {
            return Err(ErrorBody::new(ErrorCode::Internal, "試し打ちは使えません"));
        };
        self.check_trial_free()?;
        if trial.record().is_some() {
            return Err(ErrorBody::new(
                ErrorCode::Conflict,
                "別のキーボードの試し打ちが元に戻せていません。維持するか戻してから（そのキーボードを繋いでから）実行してください",
            )
            .with_data(&TrialActiveData {
                trial_active: true,
                remaining_secs: trial.remaining_secs(Instant::now()),
            }));
        }
        Ok(())
    }

    /// 書く前に記録を保存する。
    pub(super) fn trial_begin(
        &mut self,
        uid: String,
        secs: u32,
        changes: Vec<KeyDiff>,
    ) -> Result<(), ErrorBody> {
        let Some(trial) = self.trial.as_mut() else {
            return Err(ErrorBody::new(ErrorCode::Internal, "試し打ちは使えません"));
        };
        trial.begin(TrialRecord::new(uid, secs, changes)).map_err(|e| {
            ErrorBody::new(
                ErrorCode::Internal,
                format!("試し打ちの記録を保存できないので、何も書いていません: {e}"),
            )
        })
    }

    /// 書けたので数え始めて知らせる。
    pub(super) fn trial_started(&mut self, history_id: Option<u64>) -> Option<TrialStatus> {
        let now = Instant::now();
        let trial = self.trial.as_mut()?;
        trial.start(now, history_id);
        let status = trial.status(now)?;
        self.broadcaster.send(&Event::TrialStarted(status.clone()));
        self.notifier.notify(
            "Atelier: 試し打ち中",
            &format!(
                "{} 秒後に元に戻します。残すにはトレイか Atelier の画面で［維持］を押してください",
                status.seconds
            ),
        );
        Some(status)
    }

    /// 適用が途中で失敗した。書けた分をその場で戻し、戻せなければ復帰待ちのまま知らせる。
    pub(super) fn trial_abort(&mut self) {
        if let Err(e) = self.trial_revert(RevertCause::Abort) {
            log::warn!("途中で失敗した試し打ちを戻せません: {}", e.message);
            if let Some(status) = self.trial_status() {
                self.broadcaster.send(&Event::TrialStarted(status));
            }
        }
    }

    /// 期限が来ていれば元に戻す（`run` ループが呼ぶ）。
    pub fn expire_trial(&mut self, now: Instant) {
        if self.trial.as_mut().is_some_and(|t| t.expire(now)) {
            self.restore_trial();
        }
    }

    /// 復帰待ちで同じキーボードが繋がっていれば戻す（期限切れ・挿し直し・起動直後）。
    pub(super) fn restore_trial(&mut self) {
        let waiting = self.trial.as_ref().is_some_and(|t| t.deadline().is_none());
        if !waiting || !self.trial_on_connected() {
            return;
        }
        match self.trial_revert(RevertCause::Timeout) {
            Ok(_) => self.notifier.notify("Atelier", "試し打ちを元に戻しました"),
            Err(e) => {
                log::warn!("試し打ちを戻せません: {}", e.message);
                self.notifier
                    .notify("Atelier: 試し打ちを戻せませんでした", &e.message);
            }
        }
    }

    #[cfg(test)]
    pub fn trial_keep_at(&mut self, caller: Caller, now: Instant) -> Result<TrialEnded, ErrorBody> {
        self.trial_keep(caller, now)
    }

    /// 維持する。GUI・トレイからだけ（CLI から維持できると、エージェントが自分で維持できてしまう）。
    pub(super) fn trial_keep(&mut self, caller: Caller, now: Instant) -> Result<TrialEnded, ErrorBody> {
        if caller.kind != atelier_ipc::message::ClientKind::Gui {
            return Err(ErrorBody::new(
                ErrorCode::PermissionDenied,
                "試し打ちの維持は、設定 GUI かトレイからだけできます（CLI からはできません）",
            ));
        }
        let Some(trial) = self.trial.as_mut() else {
            return Err(no_trial());
        };
        let Some(record) = trial.record().cloned() else {
            return Err(no_trial());
        };
        if trial.deadline().is_none_or(|d| d <= now) {
            return Err(ErrorBody::new(
                ErrorCode::NotFound,
                "試し打ちの期限が切れたので、元に戻します",
            ));
        }
        trial
            .finish()
            .map_err(|e| ErrorBody::new(ErrorCode::Internal, format!("試し打ちの記録を消せません: {e}")))?;
        let ended = TrialEnded {
            keyboard_uid: record.keyboard_uid,
            changed_count: record.changes.len() as u32,
            skipped_count: 0,
        };
        self.audit_trial(
            caller.source(),
            "trial.keep",
            "試し打ちを維持しました".into(),
            AuditResult::Ok,
            record.history_id,
            None,
            record.changes,
        );
        self.broadcaster.send(&Event::TrialKept(ended.clone()));
        Ok(ended)
    }

    /// 今も試し打ちの値のままのキーだけを元に戻して終える。戻り値は結果と、書いたキー。
    ///
    /// 失敗したら記録も期限もそのまま（後でもう一度戻せる）。
    pub(super) fn trial_revert(
        &mut self,
        cause: RevertCause,
    ) -> Result<(TrialEnded, Vec<SetKeyResult>), ErrorBody> {
        let Some(record) = self.trial.as_ref().and_then(TrialService::record).cloned() else {
            return Err(no_trial());
        };
        if self.vial_mode {
            return Err(ErrorBody::new(
                ErrorCode::VialModeActive,
                "Vialモード中は書き込めません",
            ));
        }
        if !self.trial_on_connected() {
            return Err(ErrorBody::new(
                ErrorCode::NotConnected,
                "試し打ちをしたキーボードが繋がっていません。繋ぐと元に戻します",
            ));
        }
        let Some(kb) = self.keyboard.as_mut() else {
            return Err(self.not_connected());
        };
        let state = match keymap_service::read_state(kb) {
            Ok(s) => s,
            Err(e) => {
                let body = keymap_service::device_error(e.clone());
                self.on_device_error(&e);
                return Err(body);
            }
        };
        let changes: Vec<ApplyChange> = record
            .changes
            .iter()
            .filter(|d| {
                state
                    .keymap
                    .get(d.layer as usize)
                    .and_then(|l| l.get(d.row as usize))
                    .and_then(|r| r.get(d.col as usize))
                    == Some(&d.after)
            })
            .map(|d| ApplyChange {
                layer: d.layer,
                row: d.row,
                col: d.col,
                keycode: d.before,
                expected: d.after,
            })
            .collect();
        let skipped = (record.changes.len() - changes.len()) as u32;

        let mut written = Vec::new();
        if !changes.is_empty() {
            let Some(kb) = self.keyboard.as_mut() else {
                return Err(self.not_connected());
            };
            let report = keymap_service::apply_verified(
                kb,
                &ApplyParams {
                    changes,
                    ..Default::default()
                },
            );
            written = report.changes.iter().filter(|r| r.written).copied().collect();
            for r in &written {
                self.broadcaster.send(&Event::KeymapChanged(KeyChanged {
                    layer: r.layer,
                    row: r.row,
                    col: r.col,
                    keycode: r.after,
                }));
            }
            let history_id = if report.failure.as_ref().is_none_or(|f| f.device.is_none()) {
                self.record_history(&written, None, HistorySource::Trial, None)
            } else {
                None
            };
            let diffs: Vec<KeyDiff> = written
                .iter()
                .map(|r| KeyDiff {
                    layer: r.layer,
                    row: r.row,
                    col: r.col,
                    before: r.before,
                    after: r.after,
                })
                .collect();
            if let Err(f) = report.into_result() {
                self.audit_trial(
                    cause.source(),
                    cause.command(),
                    f.body.message.clone(),
                    AuditResult::Failed,
                    history_id,
                    Some(super::agent::code_str(f.body.code)),
                    diffs,
                );
                if let Some(e) = &f.device {
                    self.on_device_error(e);
                }
                return Err(f.body);
            }
            self.audit_trial(
                cause.source(),
                cause.command(),
                format!("試し打ちを元に戻しました（{} キー）", diffs.len()),
                AuditResult::Ok,
                history_id,
                None,
                diffs,
            );
        }

        if let Some(trial) = self.trial.as_mut() {
            trial.discard();
        }
        let ended = TrialEnded {
            keyboard_uid: record.keyboard_uid,
            changed_count: record.changes.len() as u32,
            skipped_count: skipped,
        };
        self.broadcaster.send(&Event::TrialReverted(ended.clone()));
        Ok((ended, written))
    }
}
