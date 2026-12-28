//! CLI・エージェントからのマクロの承認待ち（ipc.md §4.35〜§4.37）。`App` の一部。
//!
//! - 保存・削除は、どの呼び出し元でも承認キューに入れる（`--yes` に当たる近道は無い）
//! - 非対話のテスト実行は毎回承認キューに入れる。対話的な CLI は承認済みならそのまま実行する
//! - 監査ログと通知には、マクロ ID・名前・成否だけを入れる（コマンドや入力テキストは入れない）

use std::time::{Duration, Instant};

use atelier_ipc::message::{
    ApprovalOutcome, ApprovalResolved, ApproveMacroParams, AuditApproval, AuditEntry, AuditResult, Caller,
    ClientKind, ErrorBody, ErrorCode, Event, MacroReview, MacroReviewKind, PendingDto, Response,
};
use atelier_ipc::server::Connection;
use serde_json::Value;

use super::App;
use super::agent::{code_str, waiter_or_queued};
use crate::approval::{ApprovalQueue, Pending, PendingKind, Waiter};
use crate::audit::AuditLog;
use crate::history::rfc3339_utc;
use crate::macros::exec::Reply;
use crate::macros::request::MacroTicket;
use crate::macros::store::now_unix;

fn unavailable() -> ErrorBody {
    ErrorBody::new(ErrorCode::Internal, "マクロは使えません")
}

/// 監査ログの `command`。呼び出し元の文字列は使わない（中身が混ざらないように）。
fn command_of(review: &MacroReview) -> String {
    let verb = match review.kind {
        MacroReviewKind::Save => "apply",
        MacroReviewKind::Delete => "delete",
        MacroReviewKind::Test => "test",
    };
    format!("macro {verb} {}", review.id)
}

/// 通知・監査ログ用の名前（改行などの制御文字と、通知のマークアップになる文字は落とす）。
fn plain(name: &str) -> String {
    name.chars()
        .filter(|c| !c.is_control() && !matches!(c, '<' | '>' | '&'))
        .collect()
}

/// マクロの監査ログ1行を足す。
#[allow(clippy::too_many_arguments)]
fn append_audit(
    log: &AuditLog,
    caller: Caller,
    command: &str,
    summary: &str,
    approval_id: Option<String>,
    error: Option<ErrorCode>,
) {
    log.append(&AuditEntry {
        at: rfc3339_utc(now_unix()),
        caller: caller.source(),
        command: command.to_owned(),
        summary: summary.to_owned(),
        result: if error.is_none() {
            AuditResult::Ok
        } else {
            AuditResult::Failed
        },
        approval: if approval_id.is_some() {
            AuditApproval::Approved
        } else {
            AuditApproval::NotRequired
        },
        approval_id,
        history_id: None,
        error_code: error.and_then(|c| {
            serde_json::to_value(c)
                .ok()
                .and_then(|v| v.as_str().map(str::to_owned))
        }),
        keyboard_uid: None,
        changed_count: 0,
        changes: Vec::new(),
    });
}

impl App {
    /// `macro.request_apply`。承認待ちに入れたら `None`（応答は後で返す。`no_wait` なら ID を `Some` で返す）。
    pub(super) fn enqueue_macro_apply(
        &mut self,
        plan_id: &str,
        wait_secs: Option<u32>,
        no_wait: bool,
        caller: Caller,
        conn: Connection,
        req_id: u64,
    ) -> Option<Result<Value, ErrorBody>> {
        let prepared = match self.macros.as_mut() {
            Some(m) => m.prepare_apply(plan_id),
            None => Err(unavailable()),
        };
        match prepared {
            Ok((ticket, review)) => {
                self.push_macro_pending(ticket, review, wait_secs, no_wait, caller, conn, req_id)
            }
            Err(e) => Some(Err(e)),
        }
    }

    /// `macro.request_test`。
    pub(super) fn enqueue_macro_test(
        &mut self,
        id: &str,
        wait_secs: Option<u32>,
        no_wait: bool,
        caller: Caller,
        conn: Connection,
        req_id: u64,
    ) -> Option<Result<Value, ErrorBody>> {
        let prepared = match self.macros.as_ref() {
            Some(m) => m.prepare_test(id),
            None => Err(unavailable()),
        };
        match prepared {
            Ok((ticket, review)) => {
                self.push_macro_pending(ticket, review, wait_secs, no_wait, caller, conn, req_id)
            }
            Err(e) => Some(Err(e)),
        }
    }

    #[allow(clippy::too_many_arguments)]
    fn push_macro_pending(
        &mut self,
        ticket: MacroTicket,
        review: MacroReview,
        wait_secs: Option<u32>,
        no_wait: bool,
        caller: Caller,
        conn: Connection,
        req_id: u64,
    ) -> Option<Result<Value, ErrorBody>> {
        let wait: Duration = ApprovalQueue::wait_for(wait_secs);
        let who = if caller.is_agentic() { "AI" } else { "CLI" };
        let verb = match review.kind {
            MacroReviewKind::Save => "保存",
            MacroReviewKind::Delete => "削除",
            MacroReviewKind::Test => "実行",
        };
        let summary = format!(
            "{who} がマクロ「{}」（{}）を{verb}しようとしています",
            plain(&review.name),
            review.id
        );
        let method = match review.kind {
            MacroReviewKind::Test => "macro.request_test",
            _ => "macro.request_apply",
        };
        let dto = PendingDto {
            id: self.approvals.next_id(),
            at: rfc3339_utc(now_unix()),
            expires_at: rfc3339_utc(now_unix() + wait.as_secs()),
            expires_in_secs: wait.as_secs() as u32,
            source: caller.source(),
            method: method.to_owned(),
            command: command_of(&review),
            summary: summary.clone(),
            keyboard_uid: String::new(),
            changed_count: 0,
            changes: Vec::new(),
            findings: Vec::new(),
            macro_review: Some(Box::new(review)),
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
            kind: PendingKind::Macro(ticket),
            caller,
            waiter,
            expires: Instant::now() + wait,
        });
        reply
    }

    /// `approval.approve_macro`。GUI だけ。表示した内容と今の内容が同じときだけ実行する。
    pub(super) fn approve_macro(
        &mut self,
        params: ApproveMacroParams,
        caller: Caller,
    ) -> Result<Value, ErrorBody> {
        Self::require_gui(caller)?;
        // 期限を過ぎていたら承認させない（`run` ループが片付ける前に届いた場合）
        self.expire_approvals(Instant::now());
        let ApproveMacroParams { id, digest } = params;
        let not_found = || {
            ErrorBody::new(
                ErrorCode::NotFound,
                format!("承認待ち {id} はありません（期限切れか、処理済みかもしれません）"),
            )
        };
        let dto = self.approvals.get(&id).ok_or_else(not_found)?;
        match &dto.macro_review {
            None => {
                return Err(ErrorBody::new(
                    ErrorCode::InvalidParams,
                    "マクロの承認待ちではありません",
                ));
            }
            // 違うものを見て押している。承認待ちは残す
            Some(r) if r.digest != digest => {
                return Err(ErrorBody::new(
                    ErrorCode::Conflict,
                    "表示している内容が承認待ちと違います。開き直してください",
                ));
            }
            Some(_) => {}
        }
        // `take` で queue から抜き、中身（所有権）をここに移す。同じ承認を2回実行できない
        let p = self.approvals.take(&id).ok_or_else(not_found)?;
        let finish = |app: &mut App, outcome: ApprovalOutcome, message: Option<String>| {
            let r = app.finish_approval(&id, outcome, message);
            serde_json::to_value(&r).map_err(|e| ErrorBody::new(ErrorCode::Internal, e.to_string()))
        };
        let gone = p.caller_gone();
        let (PendingKind::Macro(ticket), Some(review)) = (p.kind, p.dto.macro_review) else {
            finish(self, ApprovalOutcome::Failed, None)?;
            return Err(ErrorBody::new(
                ErrorCode::Internal,
                "承認待ちの中身が壊れています",
            ));
        };
        let command = p.dto.command;
        let summary = p.dto.summary;
        let waiter = p.waiter;
        let respond = |outcome: Result<Value, ErrorBody>| {
            if let Some(w) = &waiter {
                w.conn.respond(Response {
                    id: w.req_id,
                    outcome,
                });
            }
        };
        if gone {
            return finish(
                self,
                ApprovalOutcome::Failed,
                Some("呼び出し元の CLI が切れていたので何もしませんでした".into()),
            );
        }
        let checked = match self.macros.as_ref() {
            Some(m) => m.ensure_unchanged(&ticket, &review),
            None => Err(unavailable()),
        };
        let result = checked.and_then(|()| match ticket {
            MacroTicket::Apply {
                op,
                id: macro_id,
                base_revision,
                after,
            } => {
                let m = self.macros.as_mut().ok_or_else(unavailable)?;
                let r = m.commit(op, macro_id, base_revision, after)?;
                serde_json::to_value(r)
                    .map(Some)
                    .map_err(|e| ErrorBody::new(ErrorCode::Internal, e.to_string()))
            }
            // 実行は別スレッド。応答と監査は終わってから
            MacroTicket::Test { .. } => Ok(None),
        });
        match result {
            Ok(Some(value)) => {
                if let Some(log) = &self.audit {
                    append_audit(log, p.caller, &command, &summary, Some(id.clone()), None);
                }
                respond(Ok(value));
                finish(self, ApprovalOutcome::Approved, None)
            }
            Ok(None) => {
                let conn = waiter.as_ref().map(|w| w.conn.clone());
                let reply = self.test_reply(p.caller, command, summary, Some(id.clone()), waiter);
                // 実行がすぐ失敗しても `failed` に直せるように、先に `approved` を記録する
                let resolved = finish(self, ApprovalOutcome::Approved, None);
                match self.macros.as_ref() {
                    Some(m) => m.run_approved(&review, conn, reply),
                    None => reply(Err(unavailable())),
                }
                resolved
            }
            Err(e) => {
                if let Some(log) = &self.audit {
                    append_audit(log, p.caller, &command, &summary, Some(id.clone()), Some(e.code));
                }
                let message = e.message.clone();
                respond(Err(e));
                finish(self, ApprovalOutcome::Failed, Some(message))
            }
        }
    }

    /// 実行が終わったら監査ログに残して、待っている接続があれば応答するクロージャ。
    fn test_reply(
        &self,
        caller: Caller,
        command: String,
        summary: String,
        approval_id: Option<String>,
        waiter: Option<Waiter>,
    ) -> Reply {
        // 実行スレッドで呼ばれるので、`App` を借りずにログの写し（パスだけ）を持たせる
        let log = self.audit.clone();
        let resolved_log = self.resolved_log.clone();
        Box::new(move |outcome| {
            // 承認した後で実行に失敗したら `failed` に直す。出力が混ざらないようにコードだけを残す
            if let (Some(id), Err(e)) = (&approval_id, &outcome) {
                resolved_log.amend(ApprovalResolved {
                    id: id.clone(),
                    outcome: ApprovalOutcome::Failed,
                    message: Some(format!(
                        "承認されましたが、実行に失敗しました（{}）",
                        code_str(e.code)
                    )),
                });
            }
            if let Some(log) = &log {
                let error = outcome.as_ref().err().map(|e| e.code);
                append_audit(log, caller, &command, &summary, approval_id, error);
            }
            if let Some(w) = &waiter {
                w.conn.respond(Response {
                    id: w.req_id,
                    outcome,
                });
            }
        })
    }

    /// CLI（対話的）の `macro.test`。承認の照合は実行スレッドがする。
    pub(super) fn run_cli_macro_test(&mut self, id: String, caller: Caller, conn: Connection, req_id: u64) {
        debug_assert!(caller.kind == ClientKind::Cli && !caller.is_agentic());
        let command = format!("macro test {id}");
        let summary = format!("マクロ {id} を実行");
        let waiter = Waiter {
            conn: conn.clone(),
            req_id,
        };
        let reply = self.test_reply(caller, command, summary, None, Some(waiter));
        match &self.macros {
            Some(m) => m.run_for_cli(id, conn, reply),
            None => reply(Err(unavailable())),
        }
    }
}
