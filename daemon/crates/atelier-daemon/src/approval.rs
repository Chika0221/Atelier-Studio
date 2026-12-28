//! 承認待ちのキュー（上位仕様 7.7.5.4）。
//!
//! 非対話（エージェント）の書き込みは、ここに入って**デスクトップ（GUI）の承認**を待つ。
//! 待っている CLI の接続（[`Connection`]）と要求 id を持っておき、承認・却下・期限切れのときに
//! デーモン本体がその接続へ応答を返す。
//!
//! `no_wait` の承認待ち（§4.41）は待っている接続を持たない。結末は [`ResolvedLog`] に残し、
//! `approval.status`（§4.42）で後から見る。
//!
//! このモジュールは時刻を自分で読まない（`Instant` を引数で受ける）ので、期限切れをテストで確かめられる。

use std::collections::VecDeque;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use atelier_ipc::message::{ApplyParams, ApprovalResolved, Caller, ErrorBody, PendingDto, Response};
use atelier_ipc::server::Connection;
use serde_json::Value;

use crate::macros::request::MacroTicket;

/// 承認待ちの既定の長さ（上位仕様 7.7.5.4「既定 120 秒」）。
pub const DEFAULT_WAIT: Duration = Duration::from_secs(120);
/// 呼び出し元が指定できる上限。
pub const MAX_WAIT: Duration = Duration::from_secs(600);
/// 覚えておく解決済みの件数（`approval.status` 用。メモリだけ）。
pub const RESOLVED_MAX: usize = 50;

/// 承認されたら何をするか。
#[derive(Debug, Clone)]
pub enum PendingKind {
    /// `keymap.apply`（`set_key` もこれに直す）。
    Apply(ApplyParams),
    /// `history.redo_now`。
    Redo,
    /// `macro.request_apply` / `macro.request_test`（承認は `approval.approve_macro`）。
    Macro(MacroTicket),
}

/// 承認待ち1件。
pub struct Pending {
    pub dto: PendingDto,
    pub kind: PendingKind,
    pub caller: Caller,
    /// 応答を待っている CLI。`no_wait` は `None`（応答済みなので、二度と応答しない）。
    pub waiter: Option<Waiter>,
    pub expires: Instant,
}

impl Pending {
    /// 待っている呼び出し元が居れば応答する。
    pub fn respond(&self, outcome: Result<Value, ErrorBody>) {
        if let Some(w) = &self.waiter {
            w.conn.respond(Response {
                id: w.req_id,
                outcome,
            });
        }
    }

    /// 待っていた呼び出し元が切れているか（`no_wait` は常に `false`）。
    pub fn caller_gone(&self) -> bool {
        self.waiter.as_ref().is_some_and(|w| !w.conn.is_alive())
    }
}

/// 応答を保留している接続と要求 id。
pub struct Waiter {
    pub conn: Connection,
    pub req_id: u64,
}

/// 解決した承認の直近 [`RESOLVED_MAX`] 件。
///
/// `Arc<Mutex<..>>` は、別スレッド（マクロの実行）からも書けるようにするための共有の入れ物。
/// clone しても中身は同じものを指す。
#[derive(Clone, Default)]
pub struct ResolvedLog(Arc<Mutex<VecDeque<ApprovalResolved>>>);

impl ResolvedLog {
    pub fn record(&self, r: ApprovalResolved) {
        let mut items = self.0.lock().unwrap();
        items.push_back(r);
        if items.len() > RESOLVED_MAX {
            items.pop_front();
        }
    }

    /// 記録済みの結末を直す（承認した後で実行に失敗したとき）。溢れて消えていたら何もしない。
    pub fn amend(&self, r: ApprovalResolved) {
        let mut items = self.0.lock().unwrap();
        if let Some(old) = items.iter_mut().find(|old| old.id == r.id) {
            *old = r;
        }
    }

    pub fn get(&self, id: &str) -> Option<ApprovalResolved> {
        self.0.lock().unwrap().iter().find(|r| r.id == id).cloned()
    }
}

#[derive(Default)]
pub struct ApprovalQueue {
    items: Vec<Pending>,
    next: u64,
}

impl ApprovalQueue {
    /// 次の承認 ID（`p1`, `p2` …。デーモンの起動ごとに 1 から）。
    pub fn next_id(&mut self) -> String {
        self.next += 1;
        format!("p{}", self.next)
    }

    /// 待ち時間（秒）を既定・上限に収める。
    pub fn wait_for(wait_secs: Option<u32>) -> Duration {
        wait_secs
            .map(|s| Duration::from_secs(u64::from(s)))
            .map_or(DEFAULT_WAIT, |d| d.clamp(Duration::from_secs(1), MAX_WAIT))
    }

    pub fn push(&mut self, p: Pending) {
        self.items.push(p);
    }

    /// 承認待ちの件数（トレイの表示用）。
    pub fn len(&self) -> usize {
        self.items.len()
    }

    /// 取り出さずに中身を見る。
    pub fn get(&self, id: &str) -> Option<&PendingDto> {
        self.items.iter().find(|p| p.dto.id == id).map(|p| &p.dto)
    }

    /// 承認・却下のために取り出す（取り出したら queue から消える）。
    pub fn take(&mut self, id: &str) -> Option<Pending> {
        let i = self.items.iter().position(|p| p.dto.id == id)?;
        Some(self.items.remove(i))
    }

    /// 期限が切れたものを取り出す。
    pub fn take_expired(&mut self, now: Instant) -> Vec<Pending> {
        self.take_where(|p| p.expires <= now)
    }

    /// 呼び出し元が切れたものを取り出す。
    pub fn take_dead(&mut self) -> Vec<Pending> {
        self.take_where(Pending::caller_gone)
    }

    fn take_where(&mut self, f: impl Fn(&Pending) -> bool) -> Vec<Pending> {
        let (gone, keep): (Vec<_>, Vec<_>) = std::mem::take(&mut self.items).into_iter().partition(f);
        self.items = keep;
        gone
    }

    /// いちばん早い期限（`run` ループの待ち時間を決める）。
    pub fn next_expiry(&self) -> Option<Instant> {
        self.items.iter().map(|p| p.expires).min()
    }

    /// 残り秒数つきの1件。
    pub fn remaining_secs(&self, id: &str, now: Instant) -> Option<u32> {
        self.items
            .iter()
            .find(|p| p.dto.id == id)
            .map(|p| secs_left(p.expires, now))
    }

    /// 一覧。`expires_in_secs` は `now` 時点の残りに直して返す。
    pub fn list(&self, now: Instant) -> Vec<PendingDto> {
        self.items
            .iter()
            .map(|p| {
                let mut dto = p.dto.clone();
                dto.expires_in_secs = secs_left(p.expires, now);
                dto
            })
            .collect()
    }
}

/// 期限までの秒数。切り上げ（残り 9.9 秒は「10 秒」と見せる）。
fn secs_left(expires: Instant, now: Instant) -> u32 {
    expires.saturating_duration_since(now).as_millis().div_ceil(1000) as u32
}
