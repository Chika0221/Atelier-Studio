//! CLI・AI エージェント向けの書き込み経路（上位仕様 7.7.5）。`App` の一部。
//!
//! - 呼び出し元（hello の申告）で経路を分ける: GUI はその場で書く / 対話的な CLI はその場で書く（端末で y/N 済み）/
//!   **非対話はデスクトップの承認を待つ**（承認キュー）
//! - ガードレール G2〜G5（`guardrail.rs`）・G7 承認・G8 監査ログ
//! - CLI の undo / redo（デーモンがその場で書く。非対話の redo だけ承認が要る）
//!
//! `mod agent;` を `app.rs` の中に置いているので、この子モジュールは `App` の private なフィールドを読み書きできる
//! （Dart の `part of` に近い。Rust は「子モジュールは親の private を見られる」）。

use std::time::{Duration, Instant};

use atelier_ipc::message::{
    ApplyChange, ApplyParams, ApplyResult, ApprovalOutcome, ApprovalResolved, ApprovalState,
    ApprovalStatusResult, AuditApproval, AuditEntry, AuditResult, Caller, ClientKind, CommandParams,
    ErrorBody, ErrorCode, Event, FindingDto, GuardReport, GuardrailData, HistoryMoveResult, HistorySource,
    HistoryWriteResult, KeyChanged, KeyDiff, KeymapState, PendingDto, Queued, QueuedResult, Request,
    Response, SetKeyResult,
};
use atelier_ipc::server::{Connection, Incoming};
use serde_json::{Value, json};

use super::App;
use super::trial::RevertCause;
use crate::approval::{ApprovalQueue, Pending, PendingKind, Waiter};
use crate::history::{Move, rfc3339_utc, summarize};
use crate::keymap_service;
use crate::macros::store::now_unix;

/// 承認待ちを作る前に確かめた、`keymap.apply` の計画。
struct Plan {
    uid: String,
    changes: Vec<SetKeyResult>,
    guard: Option<GuardReport>,
}

fn to_value<T: serde::Serialize>(v: &T) -> Result<Value, ErrorBody> {
    serde_json::to_value(v).map_err(|e| ErrorBody::new(ErrorCode::Internal, e.to_string()))
}

/// 承認待ちに入れた後の扱い。`no_wait` なら接続を手放して ID を返す（`Some`）。そうでなければ
/// 接続を持ったまま応答を保留する（`None`）。
pub(super) fn waiter_or_queued(
    no_wait: bool,
    dto: &PendingDto,
    conn: Connection,
    req_id: u64,
) -> (Option<Waiter>, Option<Result<Value, ErrorBody>>) {
    if no_wait {
        let queued = QueuedResult {
            queued: Queued {
                approval_id: dto.id.clone(),
                expires_in_secs: dto.expires_in_secs,
            },
        };
        (None, Some(to_value(&queued)))
    } else {
        (Some(Waiter { conn, req_id }), None)
    }
}

fn diff_of(r: &SetKeyResult) -> KeyDiff {
    KeyDiff {
        layer: r.layer,
        row: r.row,
        col: r.col,
        before: r.before,
        after: r.after,
    }
}

fn now() -> String {
    rfc3339_utc(now_unix())
}

/// ガードレールに止められたときのエラー（ipc.md §4.22）。
fn blocked_error(g: &GuardReport) -> ErrorBody {
    let first = g
        .findings
        .iter()
        .find(|f| f.blocking)
        .map_or("", |f| f.message.as_str());
    ErrorBody::new(
        ErrorCode::GuardrailBlocked,
        format!("ガードレールに止められました。何も書いていません: {first}"),
    )
    .with_data(&GuardrailData {
        findings: g.findings.clone(),
    })
}

impl App {
    /// 要求1件を呼び出し元つきで受ける。非対話の書き込みは承認待ちに入り、**この場では応答しない**
    /// （承認・却下・期限切れのときに、待っている接続へ返す）。
    pub fn dispatch(&mut self, inc: Incoming) {
        let Incoming {
            conn,
            id,
            request,
            caller,
        } = inc;

        // CLI の set は内部的に1件の apply（承認・履歴・監査の経路を1本にする。上位仕様 7.7.4）
        let request = match request {
            Request::KeymapSetKey(p) if caller.kind == ClientKind::Cli => Request::KeymapApply(ApplyParams {
                changes: vec![ApplyChange {
                    layer: p.layer,
                    row: p.row,
                    col: p.col,
                    keycode: p.keycode,
                    expected: p.expected,
                }],
                command: Some("keymap.set_key".into()),
                ..Default::default()
            }),
            other => other,
        };

        // 承認ダイアログを飛ばせる書き込みと実行は CLI からは通さない。マクロは承認を経る口
        // （§4.35〜§4.37）を使う。`macro.plan` は何も書かないので通す。`macro.test` は対話的な CLI だけ
        let denied_test = matches!(request, Request::MacroTest(_)) && caller.is_agentic();
        if caller.kind == ClientKind::Cli
            && (denied_test
                || matches!(
                    request,
                    Request::MacroApply(_)
                        | Request::ActionPlan(_)
                        | Request::ActionApply(_)
                        | Request::BundleImport(_)
                        | Request::ActionCreate(_)
                ))
        {
            conn.respond(Response::err(
                id,
                ErrorBody::new(
                    ErrorCode::PermissionDenied,
                    "この操作は CLI からは使えません（マクロは承認を待つ要求を、ユーザー定義アクションは設定 GUI を使ってください）",
                ),
            ));
            return;
        }

        match request {
            // アプリ別音量は音声用のスレッドで処理する（app/audio.rs）
            req @ (Request::AudioList | Request::AudioSetVolume(_) | Request::AudioSetMute(_)) => self
                .dispatch_audio(
                    req,
                    caller,
                    Box::new(move |outcome| conn.respond(Response { id, outcome })),
                ),
            Request::MacroTest(p) if caller.kind == ClientKind::Cli => {
                self.run_cli_macro_test(p.id, caller, conn, id)
            }
            Request::MacroRequestApply(p) => {
                if let Some(outcome) =
                    self.enqueue_macro_apply(&p.plan_id, p.wait_secs, p.no_wait, caller, conn.clone(), id)
                {
                    conn.respond(Response { id, outcome });
                }
            }
            Request::MacroRequestTest(p) => {
                if let Some(outcome) =
                    self.enqueue_macro_test(&p.id, p.wait_secs, p.no_wait, caller, conn.clone(), id)
                {
                    conn.respond(Response { id, outcome });
                }
            }
            // macro.test は実行に時間がかかるので、ここで待たずに実行スレッドへ渡す（ipc.md §4.12）
            Request::MacroTest(p) => self.start_macro_test(
                p.id,
                Box::new(move |outcome| conn.respond(Response { id, outcome })),
            ),
            Request::KeymapApply(p) if caller.is_agentic() && p.dry_run != Some(true) => {
                if let Some(outcome) = self.enqueue_apply(p, caller, conn.clone(), id) {
                    conn.respond(Response { id, outcome });
                }
            }
            Request::HistoryRedoNow(p) if caller.is_agentic() => {
                if let Some(outcome) = self.enqueue_redo(p, caller, conn.clone(), id) {
                    conn.respond(Response { id, outcome });
                }
            }
            other => {
                let outcome = self.handle_as(other, caller);
                conn.respond(Response { id, outcome });
            }
        }
    }

    // -----------------------------------------------------------------------
    // keymap.apply
    // -----------------------------------------------------------------------

    /// 書かずに計画する: Vialモード・接続・`base_revision`・ガードレール・照合（`expected`）。
    fn keymap_plan(&mut self, p: &ApplyParams, caller: Caller) -> Result<Plan, ErrorBody> {
        if self.vial_mode {
            return Err(ErrorBody::new(
                ErrorCode::VialModeActive,
                "Vialモード中は書き込めません",
            ));
        }
        let Some(kb) = self.keyboard.as_mut() else {
            return Err(self.not_connected());
        };
        let version = kb.keycode_version();
        let uid = kb.uid_hex();
        let state = match keymap_service::read_state(kb) {
            Ok(s) => s,
            Err(e) => {
                let body = keymap_service::device_error(e.clone());
                self.on_device_error(&e);
                return Err(body);
            }
        };
        // G2: revision 照合
        if let Some(rev) = &p.base_revision {
            let actual = keymap_service::revision_of(&state.keymap);
            if *rev != actual {
                return Err(ErrorBody::new(
                    ErrorCode::Conflict,
                    "export した後に実機のキーマップが変わっています。何も書いていません。`atelier keymap export` からやり直してください",
                )
                .with_data(&json!({"revision_mismatch": true, "actual_revision": actual})));
            }
        }
        let guard = crate::guardrail::evaluate(version, caller, &state, p);
        let kb = self.keyboard.as_ref().expect("上で確かめた");
        let changes = keymap_service::plan_apply(kb, &state, p)?;
        Ok(Plan { uid, changes, guard })
    }

    /// `keymap.apply`（`dry_run` を含む）。承認待ちにはしない（承認済みか、承認が要らない呼び出し元）。
    pub(super) fn keymap_apply(
        &mut self,
        p: ApplyParams,
        caller: Caller,
        approval: Option<String>,
    ) -> Result<Value, ErrorBody> {
        let command = p.command.clone().unwrap_or_else(|| "keymap.apply".into());
        let dry = p.dry_run == Some(true);
        let trial_secs = p.trial_secs.filter(|_| !dry);
        if !dry {
            let free = match trial_secs {
                Some(secs) => self.check_trial_start(secs),
                None => self.check_trial_free(),
            };
            if let Err(e) = free {
                // 承認されたのに書かなかったものは、監査ログに残す
                if approval.is_some() {
                    self.audit(Rec {
                        caller,
                        command: &command,
                        summary: e.message.clone(),
                        result: AuditResult::Failed,
                        approval_id: approval,
                        history_id: None,
                        error_code: Some(code_str(e.code)),
                        changes: Vec::new(),
                    });
                }
                return Err(e);
            }
        }
        let plan =
            if dry || caller.kind == ClientKind::Cli || p.base_revision.is_some() || trial_secs.is_some() {
                Some(self.keymap_plan(&p, caller)?)
            } else {
                if self.vial_mode {
                    return Err(ErrorBody::new(
                        ErrorCode::VialModeActive,
                        "Vialモード中は書き込めません",
                    ));
                }
                None
            };
        if let Some(pl) = &plan {
            if dry {
                return to_value(&ApplyResult {
                    changes: pl.changes.clone(),
                    dry_run: Some(true),
                    guard: pl.guard.clone(),
                    approval_id: None,
                    history_id: None,
                    trial: None,
                });
            }
            if let Some(g) = pl.guard.as_ref().filter(|g| g.blocked) {
                self.audit_blocked(caller, &command, g, pl.changes.iter().map(diff_of).collect());
                return Err(blocked_error(g));
            }
        }
        // 試し打ちは、書く前に「何から何にするか」を保存する（途中で落ちても戻せるように）
        let mut trial = false;
        if let (Some(secs), Some(pl)) = (trial_secs, &plan) {
            let changes: Vec<KeyDiff> = pl
                .changes
                .iter()
                .filter(|c| c.before != c.after)
                .map(diff_of)
                .collect();
            if !changes.is_empty() {
                self.trial_begin(pl.uid.clone(), secs, changes)?;
                trial = true;
            }
        }
        let guard = plan.and_then(|pl| pl.guard);

        let Some(kb) = self.keyboard.as_mut() else {
            return Err(self.not_connected());
        };
        let report = keymap_service::apply_verified(kb, &p);
        let written: Vec<SetKeyResult> = report.changes.iter().filter(|r| r.written).copied().collect();
        // 書けたキーは、途中で止まっても1キーずつ知らせる（ipc.md §4.7 手順 5）
        for r in &written {
            self.broadcaster.send(&Event::KeymapChanged(KeyChanged {
                layer: r.layer,
                row: r.row,
                col: r.col,
                keycode: r.after,
            }));
        }
        // 履歴に記録する。通信が切れて止まったときは読めないので記録しない（次の取り込みで入る）
        let history_id = if report.failure.as_ref().is_none_or(|f| f.device.is_none()) {
            self.record_history(&written, p.history_goto, caller.source(), approval.clone())
        } else {
            None
        };
        match report.into_result() {
            Ok(mut r) => {
                if !written.is_empty() {
                    self.audit_written(caller, &command, &written, approval.clone(), history_id);
                }
                r.guard = guard;
                r.approval_id = approval;
                r.history_id = history_id;
                if trial {
                    r.trial = self.trial_started(history_id);
                }
                to_value(&r)
            }
            Err(f) => {
                if let Some(e) = &f.device {
                    self.on_device_error(e);
                }
                self.audit(Rec {
                    caller,
                    command: &command,
                    summary: f.body.message.clone(),
                    result: AuditResult::Failed,
                    approval_id: approval,
                    history_id,
                    error_code: Some(code_str(f.body.code)),
                    changes: written.iter().map(diff_of).collect(),
                });
                if trial {
                    // 何も書かずに断られたなら記録を捨てる。それ以外は書けた分を戻す
                    if written.is_empty() && f.device.is_none() {
                        if let Some(t) = self.trial.as_mut() {
                            t.discard();
                        }
                    } else {
                        self.trial_abort();
                    }
                }
                Err(f.body)
            }
        }
    }

    /// 非対話の `keymap.apply` を承認待ちに入れる。その場で答えるもの（拒否・変更なし・エラー・`no_wait`）は
    /// `Some`、待たせるものは `None`。
    fn enqueue_apply(
        &mut self,
        p: ApplyParams,
        caller: Caller,
        conn: Connection,
        req_id: u64,
    ) -> Option<Result<Value, ErrorBody>> {
        let command = p.command.clone().unwrap_or_else(|| "keymap.apply".into());
        // 試し打ち中は承認待ちにも入れない
        let free = match p.trial_secs {
            Some(secs) => self.check_trial_start(secs),
            None => self.check_trial_free(),
        };
        if let Err(e) = free {
            return Some(Err(e));
        }
        let plan = match self.keymap_plan(&p, caller) {
            Ok(pl) => pl,
            Err(e) => return Some(Err(e)),
        };
        let guard = plan.guard.clone().expect("CLI の呼び出しには検査がある");
        let diffs: Vec<KeyDiff> = plan
            .changes
            .iter()
            .filter(|c| c.before != c.after)
            .map(diff_of)
            .collect();
        if guard.blocked {
            self.audit_blocked(caller, &command, &guard, diffs);
            return Some(Err(blocked_error(&guard)));
        }
        if diffs.is_empty() {
            // 変わらないなら承認は要らない
            return Some(to_value(&ApplyResult {
                changes: plan.changes,
                dry_run: None,
                guard: Some(guard),
                approval_id: None,
                history_id: None,
                trial: None,
            }));
        }
        let mut summary = format!("AI がキーマップを {} キー変更しようとしています", diffs.len());
        if let Some(secs) = p.trial_secs {
            summary.push_str(&format!("（{secs} 秒の試し打ち）"));
        }
        let no_wait = p.no_wait;
        self.push_pending(
            PendingKind::Apply(p.clone()),
            "keymap.apply",
            command,
            summary,
            plan.uid,
            diffs,
            guard.findings,
            ApprovalQueue::wait_for(p.wait_secs),
            no_wait,
            caller,
            conn,
            req_id,
        )
    }

    /// 非対話の `history.redo_now` を承認待ちに入れる。
    fn enqueue_redo(
        &mut self,
        params: CommandParams,
        caller: Caller,
        conn: Connection,
        req_id: u64,
    ) -> Option<Result<Value, ErrorBody>> {
        let CommandParams {
            command,
            wait_secs,
            no_wait,
        } = params;
        let command = command.unwrap_or_else(|| "history.redo_now".into());
        if let Err(e) = self.check_trial_free() {
            return Some(Err(e));
        }
        let (uid, actual, moved) = match self.history_target(Move::Redo) {
            Ok(t) => t,
            Err(e) => return Some(Err(e)),
        };
        let diffs = actual.diff(&moved.keymap);
        let summary = format!(
            "AI がやり直し（Redo）で {} キーを変更しようとしています",
            diffs.len()
        );
        self.push_pending(
            PendingKind::Redo,
            "history.redo_now",
            command,
            summary,
            uid,
            diffs,
            Vec::new(),
            ApprovalQueue::wait_for(wait_secs),
            no_wait,
            caller,
            conn,
            req_id,
        )
    }

    #[allow(clippy::too_many_arguments)]
    fn push_pending(
        &mut self,
        kind: PendingKind,
        method: &str,
        command: String,
        summary: String,
        uid: String,
        diffs: Vec<KeyDiff>,
        findings: Vec<FindingDto>,
        wait: Duration,
        no_wait: bool,
        caller: Caller,
        conn: Connection,
        req_id: u64,
    ) -> Option<Result<Value, ErrorBody>> {
        let id = self.approvals.next_id();
        let now_i = Instant::now();
        let dto = PendingDto {
            id,
            at: now(),
            expires_at: rfc3339_utc(now_unix() + wait.as_secs()),
            expires_in_secs: wait.as_secs() as u32,
            source: caller.source(),
            method: method.to_owned(),
            command,
            summary: summary.clone(),
            keyboard_uid: uid,
            changed_count: diffs.len() as u32,
            changes: diffs,
            findings,
            macro_review: None,
        };
        log::info!("承認待ちを登録しました: {} {}", dto.id, dto.summary);
        self.broadcaster.send(&Event::ApprovalCreated(dto.clone()));
        self.notifier.notify(
            "Atelier: 承認待ち",
            &format!(
                "{summary}。Atelier を開いて承認 / 却下してください（{} 秒以内）",
                wait.as_secs()
            ),
        );
        let (waiter, reply) = waiter_or_queued(no_wait, &dto, conn, req_id);
        self.approvals.push(Pending {
            dto,
            kind,
            caller,
            waiter,
            expires: now_i + wait,
        });
        reply
    }

    // -----------------------------------------------------------------------
    // 承認・却下・期限
    // -----------------------------------------------------------------------

    pub(super) fn require_gui(caller: Caller) -> Result<(), ErrorBody> {
        if caller.kind == ClientKind::Gui {
            Ok(())
        } else {
            Err(ErrorBody::new(
                ErrorCode::PermissionDenied,
                "承認・却下は設定 GUI からだけできます（CLI からは承認できません）",
            ))
        }
    }

    /// 承認待ちの結末を記録して全接続に知らせる。承認待ちを片付ける経路は必ずここを通る
    /// （`approval.status` の記録漏れを防ぐ）。
    pub(super) fn finish_approval(
        &mut self,
        id: &str,
        outcome: ApprovalOutcome,
        message: Option<String>,
    ) -> ApprovalResolved {
        let r = ApprovalResolved {
            id: id.to_owned(),
            outcome,
            message,
        };
        self.resolved_log.record(r.clone());
        self.broadcaster.send(&Event::ApprovalResolved(r.clone()));
        r
    }

    /// `approval.status`。読むだけなので呼び出し元は問わない。
    pub(super) fn approval_status(&mut self, id: &str) -> Result<Value, ErrorBody> {
        // 期限を過ぎていたら `expired` にしてから答える
        let now_i = Instant::now();
        self.expire_approvals(now_i);
        if let Some(secs) = self.approvals.remaining_secs(id, now_i) {
            return to_value(&ApprovalStatusResult {
                id: id.to_owned(),
                state: ApprovalState::Pending,
                message: None,
                expires_in_secs: Some(secs),
            });
        }
        let Some(r) = self.resolved_log.get(id) else {
            return Err(ErrorBody::new(
                ErrorCode::NotFound,
                format!(
                    "承認待ち {id} の記録はありません（ID の誤り、デーモンの再起動、または古くて捨てられた）"
                ),
            ));
        };
        to_value(&ApprovalStatusResult {
            id: r.id,
            state: r.outcome.into(),
            message: r.message,
            expires_in_secs: None,
        })
    }

    /// 承認する。待っていた CLI へ書き込みの結果を返し、GUI にも結末を返す。
    pub(super) fn approve(&mut self, id: &str, caller: Caller) -> Result<Value, ErrorBody> {
        Self::require_gui(caller)?;
        // マクロは中身を表示できる `approval.approve_macro` でだけ承認する
        if self.approvals.get(id).is_some_and(|d| d.macro_review.is_some()) {
            return Err(ErrorBody::new(
                ErrorCode::InvalidParams,
                "マクロの承認は approval.approve_macro を使ってください（GUI を更新してください）",
            ));
        }
        let Some(p) = self.approvals.take(id) else {
            return Err(ErrorBody::new(
                ErrorCode::NotFound,
                format!("承認待ち {id} はありません（期限切れか、処理済みかもしれません）"),
            ));
        };
        if p.caller_gone() {
            let r = self.finish_approval(
                id,
                ApprovalOutcome::Failed,
                Some("呼び出し元の CLI が切れていたので書きませんでした".into()),
            );
            return to_value(&r);
        }
        let outcome = match p.kind.clone() {
            PendingKind::Apply(params) => self.keymap_apply(params, p.caller, Some(id.to_owned())),
            PendingKind::Redo => self.history_write(
                Move::Redo,
                p.caller,
                Some(p.dto.command.clone()),
                Some(id.to_owned()),
            ),
            PendingKind::Macro(_) => unreachable!("上で断っている"),
        };
        let (oc, message) = match &outcome {
            Ok(_) => (ApprovalOutcome::Approved, None),
            Err(e) => (ApprovalOutcome::Failed, Some(e.message.clone())),
        };
        p.respond(outcome);
        let r = self.finish_approval(id, oc, message);
        to_value(&r)
    }

    /// 却下する。待っていた CLI へ `approval_rejected` を返す。
    pub(super) fn reject(&mut self, id: &str, caller: Caller) -> Result<Value, ErrorBody> {
        Self::require_gui(caller)?;
        let Some(p) = self.approvals.take(id) else {
            return Err(ErrorBody::new(
                ErrorCode::NotFound,
                format!("承認待ち {id} はありません（期限切れか、処理済みかもしれません）"),
            ));
        };
        self.audit_pending(
            &p,
            AuditResult::Rejected,
            AuditApproval::Rejected,
            "approval_rejected",
        );
        p.respond(Err(ErrorBody::new(
            ErrorCode::ApprovalRejected,
            "ユーザーが却下しました。何も書いていません。勝手にやり直さず、理由をユーザーに確認してください",
        )));
        let r = self.finish_approval(id, ApprovalOutcome::Rejected, None);
        to_value(&r)
    }

    /// 期限が切れた承認待ちを却下扱いにする（`run` ループが呼ぶ）。
    pub fn expire_approvals(&mut self, now: Instant) {
        for p in self.approvals.take_expired(now) {
            self.audit_pending(
                &p,
                AuditResult::Expired,
                AuditApproval::Expired,
                "approval_timeout",
            );
            p.respond(Err(ErrorBody::new(
                ErrorCode::ApprovalTimeout,
                "承認が期限内に行われませんでした。何も書いていません",
            )));
            self.finish_approval(&p.dto.id, ApprovalOutcome::Expired, None);
        }
    }

    /// 待っていた CLI が切れた承認待ちを片付ける（Ctrl+C などで消えたもの）。
    pub fn drop_dead_approvals(&mut self) {
        for p in self.approvals.take_dead() {
            self.finish_approval(
                &p.dto.id,
                ApprovalOutcome::Failed,
                Some("呼び出し元の CLI が切れました".into()),
            );
        }
    }

    // -----------------------------------------------------------------------
    // CLI の undo / redo（デーモンがその場で書く）
    // -----------------------------------------------------------------------

    /// 履歴の行き先を決める（実機との照合つき）。書かない。
    fn history_target(&mut self, mv: Move) -> Result<(String, KeymapState, HistoryMoveResult), ErrorBody> {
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
        Ok((uid, actual, result?))
    }

    /// 行き先の状態を実機に書く（`history.undo_now` / `history.redo_now`）。承認は呼び出し側で済んでいる前提。
    pub(super) fn history_write(
        &mut self,
        mv: Move,
        caller: Caller,
        command: Option<String>,
        approval: Option<String>,
    ) -> Result<Value, ErrorBody> {
        let method = if matches!(mv, Move::Redo) {
            "history.redo_now"
        } else {
            "history.undo_now"
        };
        let command = command.unwrap_or_else(|| method.into());
        if matches!(mv, Move::Redo) {
            self.check_trial_free()?;
        } else if self.trial_on_connected() {
            // 試し打ち中の Undo は、すぐ戻して終える
            let (_, changes) = self.trial_revert(RevertCause::Undo(caller))?;
            let uid = self.history_uid()?;
            let cursor = self.history.as_ref().map_or(0, |h| h.cursor(&uid));
            return to_value(&HistoryWriteResult {
                cursor,
                changes,
                approval_id: approval,
            });
        }
        let (uid, actual, moved) = self.history_target(mv)?;
        let diff = actual.diff(&moved.keymap);
        if diff.is_empty() {
            // 状態が同じなら書かずに現在地だけ動かす
            if let Some(h) = self.history.as_mut() {
                h.set_cursor(&uid, moved.cursor);
            }
            self.send_history_changed(&uid, None);
            return to_value(&HistoryWriteResult {
                cursor: moved.cursor,
                changes: Vec::new(),
                approval_id: approval,
            });
        }
        let params = ApplyParams {
            changes: diff
                .iter()
                .map(|d| ApplyChange {
                    layer: d.layer,
                    row: d.row,
                    col: d.col,
                    keycode: d.after,
                    expected: d.before,
                })
                .collect(),
            ..Default::default()
        };
        let Some(kb) = self.keyboard.as_mut() else {
            return Err(self.not_connected());
        };
        let report = keymap_service::apply_verified(kb, &params);
        let written: Vec<SetKeyResult> = report.changes.iter().filter(|r| r.written).copied().collect();
        for r in &written {
            self.broadcaster.send(&Event::KeymapChanged(KeyChanged {
                layer: r.layer,
                row: r.row,
                col: r.col,
                keycode: r.after,
            }));
        }
        let history_id = if report.failure.as_ref().is_none_or(|f| f.device.is_none()) {
            self.record_history(&written, Some(moved.cursor), caller.source(), approval.clone())
        } else {
            None
        };
        match report.into_result() {
            Ok(r) => {
                if !written.is_empty() {
                    self.audit_written(caller, &command, &written, approval.clone(), history_id);
                }
                let cursor = self.history.as_ref().map_or(moved.cursor, |h| h.cursor(&uid));
                to_value(&HistoryWriteResult {
                    cursor,
                    changes: r.changes,
                    approval_id: approval,
                })
            }
            Err(f) => {
                if let Some(e) = &f.device {
                    self.on_device_error(e);
                }
                self.audit(Rec {
                    caller,
                    command: &command,
                    summary: f.body.message.clone(),
                    result: AuditResult::Failed,
                    approval_id: approval,
                    history_id,
                    error_code: Some(code_str(f.body.code)),
                    changes: written.iter().map(diff_of).collect(),
                });
                Err(f.body)
            }
        }
    }

    // -----------------------------------------------------------------------
    // 監査ログ（G8）
    // -----------------------------------------------------------------------

    /// 試し打ちの維持・復帰の監査。出どころは呼び出し元（デーモンが自分で戻すときは `trial`）。
    #[allow(clippy::too_many_arguments)]
    pub(super) fn audit_trial(
        &self,
        source: HistorySource,
        command: &str,
        summary: String,
        result: AuditResult,
        history_id: Option<u64>,
        error_code: Option<String>,
        changes: Vec<KeyDiff>,
    ) {
        let Some(log) = &self.audit else { return };
        log.append(&AuditEntry {
            at: now(),
            caller: source,
            command: command.to_owned(),
            summary,
            result,
            approval: AuditApproval::NotRequired,
            approval_id: None,
            history_id,
            error_code,
            keyboard_uid: self.keyboard_uid(),
            changed_count: changes.len() as u32,
            changes: changes
                .into_iter()
                .take(atelier_ipc::message::AUDIT_CHANGES_MAX)
                .collect(),
        });
    }

    fn keyboard_uid(&self) -> Option<String> {
        self.keyboard.as_ref().map(|k| k.uid_hex())
    }

    fn audit(&self, r: Rec<'_>) {
        let Some(log) = &self.audit else { return };
        let approval = match (r.approval_id.is_some(), r.result) {
            (_, AuditResult::Rejected) => AuditApproval::Rejected,
            (_, AuditResult::Expired) => AuditApproval::Expired,
            (true, _) => AuditApproval::Approved,
            (false, _) => AuditApproval::NotRequired,
        };
        log.append(&AuditEntry {
            at: now(),
            caller: r.caller.source(),
            command: r.command.to_owned(),
            summary: r.summary,
            result: r.result,
            approval,
            approval_id: r.approval_id,
            history_id: r.history_id,
            error_code: r.error_code,
            keyboard_uid: self.keyboard_uid(),
            changed_count: r.changes.len() as u32,
            changes: r
                .changes
                .into_iter()
                .take(atelier_ipc::message::AUDIT_CHANGES_MAX)
                .collect(),
        });
    }

    /// 書けたキーの監査（成功）。
    pub(super) fn audit_written(
        &self,
        caller: Caller,
        command: &str,
        written: &[SetKeyResult],
        approval_id: Option<String>,
        history_id: Option<u64>,
    ) {
        let changes: Vec<KeyDiff> = written.iter().map(diff_of).collect();
        self.audit(Rec {
            caller,
            command,
            summary: summarize(caller.source(), &changes),
            result: AuditResult::Ok,
            approval_id,
            history_id,
            error_code: None,
            changes,
        });
    }

    fn audit_blocked(&self, caller: Caller, command: &str, g: &GuardReport, changes: Vec<KeyDiff>) {
        self.audit(Rec {
            caller,
            command,
            summary: g
                .findings
                .iter()
                .filter(|f| f.blocking)
                .map(|f| format!("{}: {}", f.guard, f.message))
                .collect::<Vec<_>>()
                .join(" / "),
            result: AuditResult::Blocked,
            approval_id: None,
            history_id: None,
            error_code: Some("guardrail_blocked".into()),
            changes,
        });
    }

    fn audit_pending(&self, p: &Pending, result: AuditResult, _approval: AuditApproval, code: &str) {
        self.audit(Rec {
            caller: p.caller,
            command: &p.dto.command,
            summary: p.dto.summary.clone(),
            result,
            approval_id: Some(p.dto.id.clone()),
            history_id: None,
            error_code: Some(code.to_owned()),
            changes: p.dto.changes.clone(),
        });
    }

    /// マクロ・アクションの書き込みの監査（中身は入れない。ID と成否だけ）。
    pub(super) fn audit_simple(&self, caller: Caller, method: &str, result: &Result<Value, ErrorBody>) {
        self.audit(Rec {
            caller,
            command: method,
            summary: match result {
                Ok(v) => v
                    .get("id")
                    .and_then(Value::as_str)
                    .map_or_else(|| "ok".to_owned(), |id| format!("id: {id}")),
                Err(e) => e.message.clone(),
            },
            result: if result.is_ok() {
                AuditResult::Ok
            } else {
                AuditResult::Failed
            },
            approval_id: None,
            history_id: None,
            error_code: result.as_ref().err().map(|e| code_str(e.code)),
            changes: Vec::new(),
        });
    }
}

/// 監査ログ1行の材料。
struct Rec<'a> {
    caller: Caller,
    command: &'a str,
    summary: String,
    result: AuditResult,
    approval_id: Option<String>,
    history_id: Option<u64>,
    error_code: Option<String>,
    changes: Vec<KeyDiff>,
}

pub(super) fn code_str(code: ErrorCode) -> String {
    serde_json::to_value(code)
        .ok()
        .and_then(|v| v.as_str().map(str::to_owned))
        .unwrap_or_default()
}
