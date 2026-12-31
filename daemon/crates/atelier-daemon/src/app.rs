//! デーモンの状態機械の本体。
//!
//! HID を開くのはこのスレッドだけ（デバイスの所有者を1か所にする）。IPC スレッドから届いた要求を
//! 順に処理し、約2秒ごとにキーボードの抜き挿しを確かめる。
//!
//! 抜き挿しの検知は「HID の列挙を2秒ごとにやり直す」で済ませている。仕様 9 の「待機のためのポーリングを
//! 作らない」は HID の**読み取り**についての要件なので、列挙はその対象外と解釈した（未決事項として報告）。
//! 将来は udev モニタ（Linux）/ WM_DEVICECHANGE（Windows）に置き換えられる。
//!
//! トレイは別スレッドで動き（[`crate::tray`]）、操作は IPC の要求と同じチャネル（[`AppMessage`]）で届く。

mod agent;
mod audio;
mod connection_popup;
mod macro_approval;
mod tray;
mod trial;

use std::sync::mpsc::{Receiver, RecvTimeoutError};
use std::time::{Duration, Instant};

use atelier_hid::{HidBackend, HidError};
use atelier_ipc::message::{
    Caller, ClientKind, ErrorBody, ErrorCode, Event, HistoryChanged, HistoryGetResult, HistorySource,
    KeyChanged, KeyboardState, KeyboardStatus, Request, SetKeyResult, TrialGetResult, VialMode,
};
use atelier_ipc::server::{Broadcaster, Incoming};
use serde_json::Value;

use crate::approval::{ApprovalQueue, ResolvedLog};
use crate::audio::AudioService;
use crate::audit::AuditLog;
use crate::diagnostics;
use crate::gui_launcher::{GuiLauncher, NoLauncher};
use crate::history::{HistoryService, Move};
use crate::keyboard::{self, ConnectedKeyboard, Discovery};
use crate::keymap_service::{self, SetKeyError};
use crate::macros::MacroService;
use crate::notify::{NoNotify, Notifier};
use crate::popup::{NoPopup, Popup};
use crate::tray::{TrayCommand, TraySink, TrayState};
use crate::trial::TrialService;

/// 抜き挿しを確かめる間隔。
pub const RESCAN_INTERVAL: Duration = Duration::from_secs(2);

/// 状態機械に届くもの。IPC とトレイを1本のチャネルにまとめると、どちらでもすぐ起きられる（ポーリングしない）。
///
/// `enum` は「どれか1つ」の型で、それぞれが違う中身を持てる（Dart の sealed class に近い）。
#[derive(Debug)]
pub enum AppMessage {
    Request(Incoming),
    Tray(TrayCommand),
}

/// IPC サーバーが要求をそのままこのチャネルに入れられるようにする変換。
impl From<Incoming> for AppMessage {
    fn from(incoming: Incoming) -> Self {
        Self::Request(incoming)
    }
}

pub struct App {
    backend: Box<dyn HidBackend>,
    keyboard: Option<Box<ConnectedKeyboard>>,
    status: KeyboardStatus,
    broadcaster: Broadcaster,
    /// Vialモード（`set_vial_mode` で切り替える）。この間 `keyboard` は常に `None`。
    vial_mode: bool,
    /// 前回試した候補のパス。変わっていなければ（権限エラー以外は）試し直さない。
    last_candidates: Vec<String>,
    /// マクロ・ユーザー定義アクション（ipc.md §4.8〜§4.16）。無ければそれらの要求は `internal` を返す。
    macros: Option<MacroService>,
    /// 適用済みの履歴（ipc.md §4.17〜§4.21）。無ければ記録せず、`history.*` は `internal` を返す。
    history: Option<HistoryService>,
    /// 監査ログ（G8。ipc.md §4.27）。無ければ記録しない。
    audit: Option<AuditLog>,
    /// 非対話の書き込みの承認待ち（ipc.md §4.23〜§4.25）。
    approvals: ApprovalQueue,
    /// 解決した承認の直近の分（ipc.md §4.42）。
    resolved_log: ResolvedLog,
    /// 承認待ちのデスクトップ通知。
    notifier: Box<dyn Notifier>,
    /// アプリ別音量（ipc.md §4.32〜§4.34）。無ければ `audio.*` は `internal` を返す。
    audio: Option<AudioService>,
    /// 試し打ち（ipc.md §4.38〜§4.40）。無ければ `trial_secs` の付いた要求は断る。
    trial: Option<TrialService>,
    /// トレイに状態を渡す口。無ければトレイなしで動く。
    tray: Option<TraySink>,
    /// トレイに最後に渡した状態（変わったときだけ渡すため）。
    tray_published: Option<TrayState>,
    /// トレイの「ウィンドウを開く」で GUI を起動する口。
    launcher: Box<dyn GuiLauncher>,
    /// 接続の変化を知らせるポップアップ。
    popup: Box<dyn Popup>,
    /// ポップアップで最後に「接続」を知らせたキーボード。
    announced: Option<connection_popup::Announced>,
}

impl App {
    pub fn new(backend: Box<dyn HidBackend>, broadcaster: Broadcaster) -> Self {
        Self {
            backend,
            keyboard: None,
            status: KeyboardStatus {
                status: KeyboardState::NotFound,
                message: Some("まだ探していません".into()),
                keyboard: None,
            },
            broadcaster,
            vial_mode: false,
            last_candidates: Vec::new(),
            macros: None,
            history: None,
            audit: None,
            approvals: ApprovalQueue::default(),
            resolved_log: ResolvedLog::default(),
            notifier: Box::new(NoNotify),
            audio: None,
            trial: None,
            tray: None,
            tray_published: None,
            launcher: Box::new(NoLauncher),
            popup: Box::new(NoPopup),
            announced: None,
        }
    }

    /// 監査ログを持たせる。
    pub fn with_audit(mut self, audit: AuditLog) -> Self {
        self.audit = Some(audit);
        self
    }

    /// 承認待ちの通知先を差し替える（既定は何もしない。main が `notify-send` を渡す）。
    pub fn with_notifier(mut self, notifier: Box<dyn Notifier>) -> Self {
        self.notifier = notifier;
        self
    }

    /// ポップアップの出し先を差し替える（既定は何もしない）。
    pub fn with_popup(mut self, popup: Box<dyn Popup>) -> Self {
        self.popup = popup;
        self
    }

    /// アプリ別音量の処理を持たせる（main で音声用のスレッドを起動して渡す）。
    pub fn with_audio(mut self, audio: AudioService) -> Self {
        self.audio = Some(audio);
        self
    }

    /// 履歴を持たせる（main で設定ディレクトリから読んで渡す）。
    pub fn with_history(mut self, history: HistoryService) -> Self {
        self.history = Some(history);
        self
    }

    /// マクロの処理を持たせる（main で設定ディレクトリと PlatformAdapter を渡して作る）。
    pub fn with_macros(mut self, macros: MacroService) -> Self {
        self.macros = Some(macros);
        self
    }

    /// `macro.test` を実行スレッドに渡す。応答は実行が終わってから `reply` で返る（このスレッドは待たない）。
    pub fn start_macro_test(&mut self, id: String, reply: crate::macros::exec::Reply) {
        match &self.macros {
            Some(m) => m.test(id, reply),
            None => reply(Err(ErrorBody::new(ErrorCode::Internal, "マクロは使えません"))),
        }
    }

    #[cfg(test)]
    pub fn status(&self) -> &KeyboardStatus {
        &self.status
    }

    /// 要求チャネルが閉じるまで回す。
    pub fn run(mut self, rx: Receiver<AppMessage>) {
        self.rescan(true);
        let mut next_scan = Instant::now() + RESCAN_INTERVAL;
        loop {
            // 前の周で状態が変わっていれば、寝る前にトレイへ反映する
            self.publish_tray();
            // 承認待ちの期限も待ち時間に入れる（期限が来たらすぐ起きて却下扱いにする）
            let deadline = self
                .approvals
                .next_expiry()
                .map_or(next_scan, |e| e.min(next_scan));
            // 試し打ち中だけ、その期限も（期限が来たらすぐ戻す）
            let deadline = self
                .trial
                .as_ref()
                .and_then(TrialService::deadline)
                .map_or(deadline, |e| e.min(deadline));
            let wait = deadline.saturating_duration_since(Instant::now());
            match rx.recv_timeout(wait) {
                Ok(AppMessage::Request(inc)) => self.dispatch(inc),
                Ok(AppMessage::Tray(command)) => self.handle_tray(command),
                Err(RecvTimeoutError::Timeout) => {}
                Err(RecvTimeoutError::Disconnected) => break,
            }
            self.expire_approvals(Instant::now());
            self.expire_trial(Instant::now());
            if Instant::now() >= next_scan {
                self.rescan(false);
                self.drop_dead_approvals();
                next_scan = Instant::now() + RESCAN_INTERVAL;
            }
        }
    }

    fn set_status(&mut self, status: KeyboardStatus) {
        if status != self.status {
            log::info!(
                "キーボードの状態: {:?} {}",
                status.status,
                status.message.as_deref().unwrap_or("")
            );
            self.status = status;
            self.broadcaster
                .send(&Event::KeyboardChanged(self.status.clone()));
            self.broadcaster
                .send(&Event::DiagnosticsChanged(diagnostics::collect(&self.status)));
        }
    }

    /// Vialモードを切り替える（ipc.md §4.3.1）。IPC の `vial_mode.set` と、トレイが呼ぶ。
    ///
    /// 呼び出し元の確認はしない（IPC 側でする）。今と同じ値なら何もしない。
    ///
    /// 入るときに試し打ち中なら、先に元へ戻す。戻せなければ入らずにエラーを返す。
    pub fn set_vial_mode(&mut self, active: bool, caller: Caller) -> Result<VialMode, ErrorBody> {
        let mode = VialMode { active };
        if active == self.vial_mode {
            return Ok(mode);
        }
        // 復帰待ちで、そのキーボードが繋がっていないときは入れる（無くしたキーボードで塞がれないように）
        let running = self.trial.as_ref().is_some_and(|t| t.deadline().is_some());
        if active && (running || self.trial_on_connected()) {
            self.trial_revert(trial::RevertCause::Manual(caller))
                .map_err(|e| {
                    ErrorBody::new(
                        e.code,
                        format!(
                            "試し打ちを元に戻せないので、Vialモードに入りません: {}",
                            e.message
                        ),
                    )
                })?;
        }
        self.vial_mode = active;
        if active {
            // 通知の停止（0xD2）はファーム側の形式が未確定なので送らない。決まったら閉じる前にここで送る。
            // `self.keyboard` は HID ハンドルを所有しているので、`None` を入れると古い値が捨てられ（drop）、
            // その場でハンドルが閉じる（Dart の dispose のように close を呼ぶ必要はない）。
            self.keyboard = None;
            self.last_candidates.clear();
            self.broadcaster.send(&Event::VialModeChanged(mode));
            self.set_status(KeyboardStatus {
                status: KeyboardState::ClosedByVialMode,
                message: Some("Vialモード中です（キーボードを手放しています）".into()),
                keyboard: None,
            });
        } else {
            // 開き直す。Vial で変えられた分は rescan が履歴に取り込む
            self.rescan(true);
            // 列挙に失敗すると状態が変わらないので、Vialモードの表示を残さない
            if self.status.status == KeyboardState::ClosedByVialMode {
                self.set_status(KeyboardStatus {
                    status: KeyboardState::Error,
                    message: Some("HID を列挙できません".into()),
                    keyboard: None,
                });
            }
            // Vial がまだ通信していて失敗したときのために、次の定期の列挙でもう一度試す
            if self.keyboard.is_none() {
                self.last_candidates.clear();
            }
            // GUI が読み直せるように、開き直した後で知らせる（ipc.md §5.1）
            self.broadcaster.send(&Event::VialModeChanged(mode));
        }
        Ok(mode)
    }

    /// 抜き挿しを確かめ、必要なら繋ぎ直す。`force` なら候補が変わっていなくても試す。
    pub fn rescan(&mut self, force: bool) {
        if self.vial_mode {
            return;
        }
        let paths: Vec<String> = match keyboard::candidates(self.backend.as_mut()) {
            Ok(list) => list.into_iter().map(|d| d.path).collect(),
            Err(e) => {
                log::warn!("HID の列挙に失敗: {e}");
                return;
            }
        };

        // 通信エラーで切断した後は、下の「変化なし」で戻る場合があるので、先に調べておく
        let gone = self.announced_is_gone(&paths);
        if let Some(kb) = &self.keyboard {
            if paths.contains(&kb.info.path) {
                return; // 繋がったまま
            }
            log::info!("キーボードが外れました: {}", kb.info.path);
            self.keyboard = None;
        }

        let changed = paths != self.last_candidates;
        let retry = force || changed || self.status.status == KeyboardState::PermissionDenied;
        self.last_candidates = paths;
        if !retry {
            if gone {
                self.announce_removed();
            }
            return;
        }
        match keyboard::discover(self.backend.as_mut()) {
            Discovery::Connected(mut kb) => {
                let status = kb.status();
                self.announce_connected(&mut kb, gone);
                self.keyboard = Some(kb);
                self.set_status(status);
                // 起動時・挿し直したときの外部変更の取り込み（ipc.md「外部変更の取り込み」）
                self.import_history();
                // 復帰待ちの試し打ちがこのキーボードのものなら戻す
                self.restore_trial();
            }
            Discovery::Failed(status) => {
                if gone {
                    self.announce_removed();
                }
                self.set_status(status);
            }
        }
    }

    /// 通信に失敗したら切断扱いにして、次の列挙で繋ぎ直す。
    fn on_device_error(&mut self, e: &HidError) {
        log::warn!("キーボードとの通信に失敗したので切断します: {e}");
        self.keyboard = None;
        self.last_candidates.clear();
        self.set_status(KeyboardStatus {
            status: KeyboardState::Error,
            message: Some(format!("キーボードとの通信に失敗しました: {e}")),
            keyboard: None,
        });
    }

    /// 実機を読んで履歴の現在地と照合し、違えば外部変更として記録する。
    pub fn import_history(&mut self) {
        // self.history と self.keyboard は別のフィールドなので、同時に &mut で借りられる
        let (Some(history), Some(kb)) = (self.history.as_mut(), self.keyboard.as_mut()) else {
            return;
        };
        let uid = kb.uid_hex();
        match keymap_service::read_state(kb) {
            Ok(actual) => {
                if history.import(&uid, &actual) {
                    self.send_history_changed(&uid, None);
                }
            }
            Err(e) => self.on_device_error(&e),
        }
    }

    /// 書けたキーを履歴に記録する（ipc.md「記録の規則」）。書いた後の全体を読み直して `after` にする。
    ///
    /// 記録した位置（項目の id、goto なら行き先）を返す。
    fn record_history(
        &mut self,
        written: &[SetKeyResult],
        goto: Option<u64>,
        source: HistorySource,
        approval: Option<String>,
    ) -> Option<u64> {
        if written.is_empty() {
            return None;
        }
        let (Some(history), Some(kb)) = (self.history.as_mut(), self.keyboard.as_mut()) else {
            return None;
        };
        let uid = kb.uid_hex();
        match keymap_service::read_state(kb) {
            Ok(after) => {
                let before = keymap_service::state_before(&after, written);
                let pos = history.record_write_with(&uid, source, before, after, goto, approval);
                if let Some(pos) = pos {
                    self.send_history_changed(&uid, Some((source, pos, written.len() as u32)));
                }
                pos
            }
            Err(e) => {
                // 書き込み自体は成功している。次に繋がったときの取り込みで external として入る
                log::warn!("履歴のための読み直しに失敗しました: {e}");
                self.on_device_error(&e);
                None
            }
        }
    }

    /// `history.changed` を送る。`added` は今回の項目の出どころ・位置・変わったキー数（取り込みなどは `None`）。
    fn send_history_changed(&self, uid: &str, added: Option<(HistorySource, u64, u32)>) {
        let cursor = self.history.as_ref().map_or(0, |h| h.cursor(uid));
        self.broadcaster.send(&Event::HistoryChanged(HistoryChanged {
            keyboard_uid: uid.to_owned(),
            cursor,
            source: added.map(|a| a.0),
            entry_id: added.map(|a| a.1),
            changed_count: added.map(|a| a.2),
        }));
    }

    /// `history.*` の共通の前提（履歴がある・繋がっている）。繋がっているキーボードの UID を返す。
    fn history_uid(&self) -> Result<String, ErrorBody> {
        if self.history.is_none() {
            return Err(ErrorBody::new(ErrorCode::Internal, "履歴は使えません"));
        }
        match &self.keyboard {
            Some(kb) => Ok(kb.uid_hex()),
            None => Err(self.not_connected()),
        }
    }

    /// GUI 向けの Undo / Redo / goto（ipc.md §4.19〜§4.21）。書き込まず、照合して行き先の状態を返す。
    fn history_move(&mut self, mv: Move) -> Result<Value, ErrorBody> {
        if self.vial_mode {
            return Err(ErrorBody::new(
                ErrorCode::VialModeActive,
                "Vialモード中は履歴を辿れません",
            ));
        }
        let uid = self.history_uid()?;
        let (Some(history), Some(kb)) = (self.history.as_mut(), self.keyboard.as_mut()) else {
            unreachable!("history_uid で確かめた");
        };
        let actual = match keymap_service::read_state(kb) {
            Ok(s) => s,
            Err(e) => {
                let body = keymap_service::device_error(e.clone());
                self.on_device_error(&e);
                return Err(body);
            }
        };
        let (result, changed) = history.plan_move(&uid, &actual, mv);
        if changed {
            self.send_history_changed(&uid, None);
        }
        let r = result?;
        serde_json::to_value(&r).map_err(|e| ErrorBody::new(ErrorCode::Internal, e.to_string()))
    }

    fn not_connected(&self) -> ErrorBody {
        if self.vial_mode {
            return ErrorBody::new(ErrorCode::VialModeActive, "Vialモード中はキーボードを使えません");
        }
        let reason = self.status.message.clone().unwrap_or_default();
        ErrorBody::new(
            ErrorCode::NotConnected,
            format!("キーボードが繋がっていません。{reason}"),
        )
    }

    /// GUI（人が操作する呼び出し元）からの要求1件を処理する（テスト用の近道。本番は `dispatch`）。
    #[cfg(test)]
    pub fn handle(&mut self, request: Request) -> Result<Value, ErrorBody> {
        self.handle_as(request, Caller::gui())
    }

    /// 呼び出し元を指定して要求1件を処理する（承認待ちにせず、その場で答えられるもの）。
    pub fn handle_as(&mut self, request: Request, caller: Caller) -> Result<Value, ErrorBody> {
        fn to_value<T: serde::Serialize>(v: &T) -> Result<Value, ErrorBody> {
            serde_json::to_value(v).map_err(|e| ErrorBody::new(ErrorCode::Internal, e.to_string()))
        }
        match request {
            // hello はサーバーが処理するのでここには来ない
            Request::Hello(_) => Err(ErrorBody::new(
                ErrorCode::Internal,
                "hello は IPC サーバーが処理します",
            )),
            // 音声用のスレッドで処理して後から応答するので、`dispatch` で受ける
            Request::AudioList | Request::AudioSetVolume(_) | Request::AudioSetMute(_) => Err(
                ErrorBody::new(ErrorCode::Internal, "audio.* は dispatch で受けます"),
            ),
            Request::DiagnosticsGet => to_value(&diagnostics::collect(&self.status)),
            Request::VialModeGet => to_value(&VialMode {
                active: self.vial_mode,
            }),
            Request::VialModeSet(p) => {
                // CLI（エージェントを含む）も承認なしで切り替えられる（書き込みではない。上位仕様 7.7.5.4）。
                // 人の GUI 操作と違って後から追えるように、CLI の分は監査ログに残す
                let result = self.set_vial_mode(p.active, caller).and_then(|m| to_value(&m));
                if caller.kind == ClientKind::Cli {
                    self.audit_simple(
                        caller,
                        if p.active { "vial_mode.on" } else { "vial_mode.off" },
                        &result,
                    );
                }
                result
            }
            Request::KeyboardGet => to_value(&self.status),
            Request::KeymapGet => {
                let Some(kb) = self.keyboard.as_mut() else {
                    return Err(self.not_connected());
                };
                match keymap_service::read_keymap(kb) {
                    Ok(r) => to_value(&r),
                    Err(e) => {
                        let body = keymap_service::device_error(e.clone());
                        self.on_device_error(&e);
                        Err(body)
                    }
                }
            }
            Request::KeymapApply(p) => self.keymap_apply(p, caller, None),
            req @ (Request::MacroList
            | Request::MacroGet(_)
            | Request::MacroPlan(_)
            | Request::MacroApply(_)
            | Request::MacroTest(_)
            | Request::ActionList
            | Request::ActionGet(_)
            | Request::ActionPlan(_)
            | Request::ActionApply(_)
            | Request::BundleExport(_)
            | Request::BundleInspect(_)
            | Request::BundleImport(_)
            | Request::ActionCreate(_)) => {
                // CLI は承認を経る口（§4.35）だけ。ここでも断っておく（`dispatch` と二重の柵）
                if caller.kind == ClientKind::Cli
                    && matches!(req, Request::MacroApply(_) | Request::MacroTest(_))
                {
                    return Err(ErrorBody::new(
                        ErrorCode::PermissionDenied,
                        "CLI からのマクロの保存・実行は承認が必要です",
                    ));
                }
                let method = req.method();
                let writes = matches!(
                    req,
                    Request::MacroApply(_)
                        | Request::ActionApply(_)
                        | Request::BundleImport(_)
                        | Request::ActionCreate(_)
                );
                let result = match self.macros.as_mut() {
                    Some(m) => m.handle(req),
                    None => Err(ErrorBody::new(ErrorCode::Internal, "マクロは使えません")),
                };
                if writes {
                    self.audit_simple(caller, method, &result);
                }
                result
            }
            Request::HistoryList => {
                let uid = self.history_uid()?;
                let h = self.history.as_ref().expect("history_uid で確かめた");
                to_value(&h.list(&uid))
            }
            Request::HistoryGet(p) => {
                let uid = self.history_uid()?;
                let h = self.history.as_ref().expect("history_uid で確かめた");
                to_value(&HistoryGetResult {
                    entry: h.get(&uid, p.id)?,
                })
            }
            // 試し打ち中は履歴を移動させない。CLI の `undo` の確認表示（書かない）だけは通す
            Request::HistoryUndo => {
                if caller.kind != ClientKind::Cli {
                    self.check_trial_free()?;
                }
                self.history_move(Move::Undo)
            }
            Request::HistoryRedo => {
                self.check_trial_free()?;
                self.history_move(Move::Redo)
            }
            Request::HistoryGoto(p) => {
                self.check_trial_free()?;
                self.history_move(Move::Goto(p.id))
            }
            Request::TrialGet => to_value(&TrialGetResult {
                trial: self.trial_status(),
            }),
            Request::TrialKeep => to_value(&self.trial_keep(caller, Instant::now())?),
            Request::TrialRevert => {
                let (ended, _) = self.trial_revert(trial::RevertCause::Manual(caller))?;
                to_value(&ended)
            }
            Request::HistoryUndoNow(p) => self.history_write(Move::Undo, caller, p.command, None),
            Request::HistoryRedoNow(p) => self.history_write(Move::Redo, caller, p.command, None),
            Request::ApprovalList => to_value(&atelier_ipc::message::ApprovalListResult {
                pending: self.approvals.list(Instant::now()),
            }),
            Request::ApprovalApprove(p) => self.approve(&p.id, caller),
            Request::ApprovalReject(p) => self.reject(&p.id, caller),
            Request::ApprovalStatus(p) => self.approval_status(&p.id),
            Request::AuditList(p) => to_value(&atelier_ipc::message::AuditListResult {
                entries: self
                    .audit
                    .as_ref()
                    .map_or_else(Vec::new, |a| a.list(p.limit, p.since.as_deref())),
            }),
            Request::ApprovalApproveMacro(p) => self.approve_macro(p, caller),
            // 応答を保留するので `dispatch` が受ける
            Request::MacroRequestApply(_) | Request::MacroRequestTest(_) => Err(ErrorBody::new(
                ErrorCode::Internal,
                "承認待ちの要求は dispatch で受けます",
            )),
            Request::KeymapSetKey(p) => {
                if self.vial_mode {
                    return Err(ErrorBody::new(
                        ErrorCode::VialModeActive,
                        "Vialモード中は書き込めません",
                    ));
                }
                self.check_trial_free()?;
                let Some(kb) = self.keyboard.as_mut() else {
                    return Err(self.not_connected());
                };
                match keymap_service::set_key_verified(kb, p) {
                    Ok(r) => {
                        if r.written {
                            self.broadcaster.send(&Event::KeymapChanged(KeyChanged {
                                layer: r.layer,
                                row: r.row,
                                col: r.col,
                                keycode: r.after,
                            }));
                            let hid = self.record_history(&[r], None, caller.source(), None);
                            self.audit_written(caller, "keymap.set_key", &[r], None, hid);
                        }
                        to_value(&r)
                    }
                    Err(SetKeyError::Device(e)) => {
                        let body = keymap_service::device_error(e.clone());
                        self.on_device_error(&e);
                        Err(body)
                    }
                    Err(err) => Err(err.into_body()),
                }
            }
        }
    }
}
