//! CLI・エージェントからの承認待ちの中身を作る・承認されたら実行する（ipc.md §4.35〜§4.37）。
//!
//! 流れは「内容を作る（[`MacroReview`]）→ GUI が見せて承認 → **作り直して同じときだけ**実行」。
//! 承認待ちそのもの（期限・接続）は `app/macro_approval.rs` が持つ。

use atelier_ipc::message::{
    ErrorBody, ErrorCode, MacroApplyResult, MacroDto, MacroOp, MacroReview, MacroReviewKind,
};
use atelier_ipc::server::Connection;

use super::exec::{self, Job, Pin, Reply};
use super::{MacroService, PlanKind, err, io_err, load_macro, sha256_hex};

/// 承認されたら何をするか。承認待ちの間はデーモンのメモリにだけ持つ（呼び出し元は書き換えられない）。
#[derive(Debug, Clone)]
pub enum MacroTicket {
    /// 保存・削除。`macro.plan` の計画そのもの。
    Apply {
        op: MacroOp,
        id: String,
        base_revision: Option<String>,
        after: Option<String>,
    },
    /// テスト実行。
    Test { id: String },
}

/// `.atmacro` の全文を IPC の形に読む（読めなければ `None`）。
fn parse_dto(text: &str) -> Option<MacroDto> {
    serde_json::from_str(text).ok()
}

fn changed() -> ErrorBody {
    err(
        ErrorCode::Conflict,
        "承認待ちの間に内容が変わりました。何もしていません。内容を確かめてからやり直してください",
    )
}

impl MacroService {
    /// `plan_id` を取り出して（以後は使えない）、承認待ちにする中身を作る。
    pub fn prepare_apply(&mut self, plan_id: &str) -> Result<(MacroTicket, MacroReview), ErrorBody> {
        let PlanKind::Macro {
            op,
            id,
            base_revision,
            after,
        } = self.take_plan(plan_id)?
        else {
            return Err(err(
                ErrorCode::PlanExpired,
                "この plan_id はマクロの計画ではありません。plan からやり直してください",
            ));
        };
        let ticket = MacroTicket::Apply {
            op,
            id,
            base_revision,
            after,
        };
        let review = self.review(&ticket)?;
        Ok((ticket, review))
    }

    /// テスト実行の承認待ちの中身を作る。未承認のものがあれば、承認待ちに入れる前にエラー。
    pub fn prepare_test(&self, id: &str) -> Result<(MacroTicket, MacroReview), ErrorBody> {
        exec::check_approved(&self.store, &self.broadcaster, id, None).map_err(|e| err(e.code, e.message))?;
        let ticket = MacroTicket::Test { id: id.to_owned() };
        let review = self.review(&ticket)?;
        Ok((ticket, review))
    }

    /// 今のファイルから、承認画面に出す内容を作る。
    fn review(&self, ticket: &MacroTicket) -> Result<MacroReview, ErrorBody> {
        let (kind, id, after) = match ticket {
            MacroTicket::Apply { op, id, after, .. } => {
                let kind = match op {
                    MacroOp::Delete => MacroReviewKind::Delete,
                    _ => MacroReviewKind::Save,
                };
                (kind, id, after.clone())
            }
            MacroTicket::Test { id } => (MacroReviewKind::Test, id, None),
        };
        let approvals = self.store.load_approvals();
        let current = load_macro(&self.store, &approvals, id).map_err(io_err)?;
        if let MacroTicket::Apply { base_revision, .. } = ticket
            && current.as_ref().map(|m| &m.revision) != base_revision.as_ref()
        {
            return Err(changed());
        }
        let before = current.map(|m| String::from_utf8_lossy(&m.bytes).into_owned());
        // 中身を見せる定義: 保存は書く内容、テストは今の内容。削除は呼び先まで実行しないので調べない
        let shown = match kind {
            MacroReviewKind::Save => after.as_deref(),
            MacroReviewKind::Test => before.as_deref(),
            MacroReviewKind::Delete => None,
        };
        let (actions, macros) = match shown.and_then(parse_dto) {
            Some(dto) => self.validate_macro(&dto)?,
            None => Default::default(),
        };
        let name = after
            .as_deref()
            .or(before.as_deref())
            .and_then(parse_dto)
            .map_or_else(|| id.clone(), |m| m.name);
        let mut review = MacroReview {
            kind,
            id: id.clone(),
            name,
            before,
            after,
            actions,
            macros,
            used_by: match kind {
                MacroReviewKind::Delete => self.callers_of(id),
                _ => Vec::new(),
            },
            digest: String::new(),
        };
        let bytes = serde_json::to_vec(&review).map_err(|e| err(ErrorCode::Internal, e.to_string()))?;
        review.digest = sha256_hex(&bytes);
        Ok(review)
    }

    /// 承認の時点の内容が、画面に出したものと同じか。
    pub fn ensure_unchanged(&self, ticket: &MacroTicket, shown: &MacroReview) -> Result<(), ErrorBody> {
        match self.review(ticket) {
            Ok(now) if now == *shown => Ok(()),
            _ => Err(changed()),
        }
    }

    /// 承認された保存・削除を書く。
    pub fn commit(
        &mut self,
        op: MacroOp,
        id: String,
        base_revision: Option<String>,
        after: Option<String>,
    ) -> Result<MacroApplyResult, ErrorBody> {
        self.commit_macro(op, id, base_revision, after)
    }

    /// 承認されたテスト実行を、表示した内容に固定して実行スレッドに渡す。
    /// `conn` が `None`（`no_wait`）なら、呼び出し元が切れていても実行する。
    pub fn run_approved(&self, shown: &MacroReview, conn: Option<Connection>, reply: Reply) {
        let mut pin = Pin::default();
        if let Some(text) = &shown.before {
            pin.macros.insert(shown.id.clone(), sha256_hex(text.as_bytes()));
        }
        for m in &shown.macros {
            if let Some(text) = &m.content {
                pin.macros.insert(m.id.clone(), sha256_hex(text.as_bytes()));
            }
        }
        for a in &shown.actions {
            if let Some(hash) = &a.hash {
                pin.actions.insert(a.id.clone(), hash.clone());
            }
        }
        self.submit(Job {
            id: shown.id.clone(),
            reply,
            pin: Some(pin),
            caller_conn: conn,
        });
    }

    /// 対話的な CLI のテスト実行（承認済みなら実行する。順番待ちの間に切れたら実行しない）。
    pub fn run_for_cli(&self, id: String, conn: Connection, reply: Reply) {
        self.submit(Job {
            id,
            reply,
            pin: None,
            caller_conn: Some(conn),
        });
    }
}
