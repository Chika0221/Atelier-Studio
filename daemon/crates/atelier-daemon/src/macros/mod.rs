//! マクロとユーザー定義アクション（ipc.md §4.8〜§4.16、上位仕様 7.3.3）。
//!
//! - [`store`] — ファイル（`.atmacro`・`actions/<id>/`・`approvals.json`）とハッシュ
//! - [`exec`] — 実行（専用スレッド）
//! - ここ（[`MacroService`]）: 一覧・取得・plan → apply（承認）。`App` のスレッドで動く
//!
//! 承認の流れ（plan → 承認 → apply）:
//! 1. `*.plan` で検証し、全文と短命の `plan_id` を返す（何も書かない）。計画はメモリにだけ持つ
//! 2. GUI が全文を見せ、ユーザーが承認したら `*.apply {plan_id}`
//! 3. apply は計画を取り出して（1回きり）、前提（revision・ハッシュ）が今も同じなら書く
//!
//! `plan_id` なしで書く口は作らない。

pub mod bundle;
pub mod exec;
pub mod request;
pub mod scaffold;
pub mod store;

#[cfg(test)]
pub mod tests;

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::mpsc::Sender;
use std::time::{Duration, Instant};

use atelier_core::macros::{
    ActionDef, CallError, Macro, ParamKind, check_custom_params, parse_action_file, parse_macro,
    parse_macro_file, resolve_calls,
};
use atelier_ipc::message::{
    ActionApplyResult, ActionChanged, ActionDetail, ActionGetResult, ActionListResult, ActionOp,
    ActionPlanParams, ActionPlanResult, ActionSummary, ApprovalStatus, CalledMacro, ErrorBody, ErrorCode,
    Event, FileChange, FileChangeKind, FileEntry, MacroActionDto, MacroApplyResult, MacroChangeKind,
    MacroChanged, MacroDto, MacroGetResult, MacroListResult, MacroOp, MacroPlanParams, MacroPlanResult,
    MacroSummary, ParamDto, ParamType, Request, RunDto,
};
use atelier_ipc::server::Broadcaster;
use serde::Serialize;
use serde_json::Value;

use crate::platform::PlatformAdapter;
use exec::{Job, Reply};
use store::{ACTION_FILE, ActionApproval, ActionScan, Approvals, MacroApproval, Store, now_unix, sha256_hex};

/// `plan_id` の寿命。
pub const PLAN_TTL: Duration = Duration::from_secs(600);
/// FileEntry の `content` に全文を入れる上限。
const MAX_SHOWN_FILE: u64 = 256 * 1024;

// ---------------------------------------------------------------------------
// ファイルを読んで状態を決める（App のスレッドと実行スレッドの両方から使う）
// ---------------------------------------------------------------------------

/// 読んだ `.atmacro`。
pub struct LoadedMacro {
    pub bytes: Vec<u8>,
    pub revision: String,
    /// 検証済みのマクロと、GUI に返す形。読めなければ理由。
    pub parsed: Result<(Macro, MacroDto), String>,
    pub status: ApprovalStatus,
}

/// `.atmacro` を読んで、検証し、承認記録と照合する。ファイルが無ければ `None`。
pub fn load_macro(store: &Store, approvals: &Approvals, id: &str) -> std::io::Result<Option<LoadedMacro>> {
    let Some(bytes) = store.read_macro(id)? else {
        return Ok(None);
    };
    let revision = sha256_hex(&bytes);
    let parsed = parse_macro_bytes(&bytes, id);
    let status = match (&parsed, approvals.macros.get(id)) {
        (Err(_), _) => ApprovalStatus::Invalid,
        (Ok(_), None) => ApprovalStatus::Unapproved,
        (Ok(_), Some(a)) if a.sha256 != revision => ApprovalStatus::Modified,
        (Ok(_), Some(_)) => ApprovalStatus::Approved,
    };
    Ok(Some(LoadedMacro {
        bytes,
        revision,
        parsed,
        status,
    }))
}

fn parse_macro_bytes(bytes: &[u8], id: &str) -> Result<(Macro, MacroDto), String> {
    let v: Value = serde_json::from_slice(bytes).map_err(|e| format!("JSON として読めません: {e}"))?;
    let mac = parse_macro_file(&v)?;
    if mac.id != id {
        return Err(format!("id {} がファイル名（{id}.atmacro）と違います", mac.id));
    }
    // core の検証を通ったものは IPC の形でも必ず読める（形を揃えてある）
    let dto: MacroDto = serde_json::from_value(v).map_err(|e| e.to_string())?;
    Ok((mac, dto))
}

/// 読んだユーザー定義アクション。
pub struct InspectedAction {
    pub scan: ActionScan,
    pub def: Result<ActionDef, String>,
    pub status: ApprovalStatus,
    pub message: Option<String>,
    pub changed: Vec<FileChange>,
}

/// アクションのディレクトリを読んで、検証し、承認記録と照合する。ディレクトリが無ければ `None`。
pub fn inspect_action(
    store: &Store,
    approvals: &Approvals,
    id: &str,
) -> std::io::Result<Option<InspectedAction>> {
    let Some(scan) = store.scan_action(id)? else {
        return Ok(None);
    };
    let def = match (&scan.problem, scan.file(ACTION_FILE)) {
        (Some(p), _) => Err(p.clone()),
        (None, None) => Err(format!("{ACTION_FILE} がありません")),
        (None, Some(f)) => serde_json::from_slice::<Value>(&f.bytes)
            .map_err(|e| format!("{ACTION_FILE} を JSON として読めません: {e}"))
            .and_then(|v| parse_action_file(&v).map_err(|e| format!("{ACTION_FILE}: {e}"))),
    };
    let approval = approvals.actions.get(id);
    let (status, message) = match (&def, approval) {
        (Err(e), _) => (ApprovalStatus::Invalid, Some(e.clone())),
        (Ok(_), None) => (ApprovalStatus::Unapproved, None),
        (Ok(_), Some(a)) if a.sha256 != scan.hash => (
            ApprovalStatus::Modified,
            Some("承認後にファイルが変わりました。再承認が必要です".to_string()),
        ),
        (Ok(_), Some(_)) => (ApprovalStatus::Approved, None),
    };
    let changed = match approval {
        Some(a) if a.sha256 != scan.hash => changed_files(a, &scan),
        _ => Vec::new(),
    };
    Ok(Some(InspectedAction {
        scan,
        def,
        status,
        message,
        changed,
    }))
}

/// 承認時から変わったファイル。
fn changed_files(approval: &ActionApproval, scan: &ActionScan) -> Vec<FileChange> {
    let mut out = Vec::new();
    for f in &scan.files {
        match approval.files.get(&f.path) {
            None => out.push(FileChange {
                path: f.path.clone(),
                change: FileChangeKind::Added,
            }),
            Some(h) if *h != f.sha256 => out.push(FileChange {
                path: f.path.clone(),
                change: FileChangeKind::Modified,
            }),
            _ => {}
        }
    }
    for path in approval.files.keys() {
        if scan.file(path).is_none() {
            out.push(FileChange {
                path: path.clone(),
                change: FileChangeKind::Removed,
            });
        }
    }
    out.sort_by(|a, b| a.path.cmp(&b.path));
    out
}

fn action_detail(id: &str, a: &InspectedAction, dir: &std::path::Path) -> ActionDetail {
    let (name, description, params, run, timeout_ms) = match &a.def {
        Ok(d) => (
            d.name.clone(),
            d.description.clone(),
            d.params.iter().map(param_dto).collect(),
            RunDto {
                linux: d.run.linux.clone(),
                windows: d.run.windows.clone(),
            },
            d.timeout_ms,
        ),
        Err(_) => (id.to_string(), None, Vec::new(), RunDto::default(), None),
    };
    ActionDetail {
        id: id.into(),
        name,
        description,
        status: a.status,
        hash: a.scan.problem.is_none().then(|| a.scan.hash.clone()),
        message: a.message.clone(),
        params,
        run,
        timeout_ms,
        files: a
            .scan
            .files
            .iter()
            .map(|f| FileEntry {
                path: f.path.clone(),
                size: f.bytes.len() as u64,
                content: (f.bytes.len() as u64 <= MAX_SHOWN_FILE)
                    .then(|| String::from_utf8(f.bytes.clone()).ok())
                    .flatten(),
            })
            .collect(),
        changed_files: a.changed.clone(),
        dir: Some(dir.display().to_string()),
    }
}

fn param_dto(p: &atelier_core::macros::ParamDef) -> ParamDto {
    ParamDto {
        name: p.name.clone(),
        kind: match p.kind {
            ParamKind::String => ParamType::String,
            ParamKind::Number => ParamType::Number,
            ParamKind::Boolean => ParamType::Boolean,
            ParamKind::Choice => ParamType::Choice,
        },
        required: p.required,
        description: p.description.clone(),
        default: p.default.clone(),
        choices: (!p.choices.is_empty()).then(|| p.choices.clone()),
    }
}

/// `.atmacro` に書く全文。`format` を先頭に、2 スペースの字下げ、末尾に改行。
pub fn render_macro_file(m: &MacroDto) -> String {
    #[derive(Serialize)]
    struct MacroFile<'a> {
        format: u64,
        id: &'a str,
        name: &'a str,
        actions: &'a [MacroActionDto],
    }
    let mut s = serde_json::to_string_pretty(&MacroFile {
        format: atelier_core::macros::FORMAT_VERSION,
        id: &m.id,
        name: &m.name,
        actions: &m.actions,
    })
    .expect("serialize");
    s.push('\n');
    s
}

// ---------------------------------------------------------------------------
// サービス本体
// ---------------------------------------------------------------------------

enum PlanKind {
    Macro {
        op: MacroOp,
        id: String,
        base_revision: Option<String>,
        /// 書く全文（delete は無し）。
        after: Option<String>,
    },
    Action {
        op: ActionOp,
        id: String,
        hash: String,
    },
}

struct Plan {
    kind: PlanKind,
    expires: Instant,
}

/// マクロとユーザー定義アクションの要求を処理する。`App` が1つ持つ。
pub struct MacroService {
    store: Store,
    broadcaster: Broadcaster,
    plans: HashMap<String, Plan>,
    plan_ttl: Duration,
    executor: Sender<Job>,
}

fn err(code: ErrorCode, message: impl Into<String>) -> ErrorBody {
    ErrorBody::new(code, message)
}

fn io_err(e: std::io::Error) -> ErrorBody {
    err(ErrorCode::Internal, format!("ファイルを読み書きできません: {e}"))
}

fn to_value<T: Serialize>(v: &T) -> Result<Value, ErrorBody> {
    serde_json::to_value(v).map_err(|e| err(ErrorCode::Internal, e.to_string()))
}

impl MacroService {
    /// `config_dir` は設定ディレクトリ（`daemon.json` と同じ場所）。実行スレッドもここで起動する。
    pub fn new(config_dir: PathBuf, platform: Box<dyn PlatformAdapter>, broadcaster: Broadcaster) -> Self {
        let store = Store::new(config_dir);
        let executor = exec::spawn(store.clone(), platform, broadcaster.clone());
        Self {
            store,
            broadcaster,
            plans: HashMap::new(),
            plan_ttl: PLAN_TTL,
            executor,
        }
    }

    /// `plan_id` の寿命を変える（テスト用）。
    #[cfg(test)]
    pub fn set_plan_ttl(&mut self, ttl: Duration) {
        self.plan_ttl = ttl;
    }

    /// `macro.test` 以外の要求を処理する。
    pub fn handle(&mut self, request: Request) -> Result<Value, ErrorBody> {
        match request {
            Request::MacroList => to_value(&self.list_macros()),
            Request::MacroGet(p) => to_value(&self.get_macro(&p.id)?),
            Request::MacroPlan(p) => to_value(&self.plan_macro(p)?),
            Request::MacroApply(p) => to_value(&self.apply_macro(&p.plan_id)?),
            Request::ActionList => to_value(&self.list_actions()),
            Request::ActionGet(p) => to_value(&self.get_action(&p.id)?),
            Request::ActionPlan(p) => to_value(&self.plan_action(p)?),
            Request::ActionApply(p) => to_value(&self.apply_action(&p.plan_id)?),
            Request::BundleExport(p) => to_value(&self.export_bundle(p)?),
            Request::BundleInspect(p) => to_value(&self.inspect_bundle(&p.pack)?),
            Request::BundleImport(p) => to_value(&self.import_bundle(p)?),
            Request::ActionCreate(p) => to_value(&self.create_action(p)?),
            Request::MacroTest(_) => Err(err(
                ErrorCode::Internal,
                "macro.test は MacroService::test で受けます",
            )),
            other => Err(err(
                ErrorCode::Internal,
                format!("マクロの要求ではありません: {}", other.method()),
            )),
        }
    }

    /// `macro.test`: 実行スレッドに入れる。終わったら `reply` が呼ばれる（このスレッドは待たない）。
    pub fn test(&self, id: String, reply: Reply) {
        self.submit(Job {
            id,
            reply,
            pin: None,
            caller_conn: None,
        });
    }

    /// 実行スレッドに1件渡す。
    pub fn submit(&self, job: Job) {
        if let Err(e) = self.executor.send(job) {
            // 実行スレッドが落ちている（通常は無い）
            (e.0.reply)(Err(err(
                ErrorCode::Internal,
                "マクロ実行スレッドが止まっています",
            )));
        }
    }

    // --- マクロ ---------------------------------------------------------

    fn list_macros(&self) -> MacroListResult {
        let approvals = self.store.load_approvals();
        let mut macros = Vec::new();
        for id in self.store.macro_ids() {
            match load_macro(&self.store, &approvals, &id) {
                Ok(Some(m)) => macros.push(match &m.parsed {
                    Ok((mac, _)) => MacroSummary {
                        id,
                        name: mac.name.clone(),
                        revision: m.revision,
                        status: m.status,
                        action_count: mac.actions.len() as u32,
                        message: None,
                    },
                    Err(e) => MacroSummary {
                        name: id.clone(),
                        id,
                        revision: m.revision,
                        status: ApprovalStatus::Invalid,
                        action_count: 0,
                        message: Some(e.clone()),
                    },
                }),
                Ok(None) => {}
                Err(e) => log::warn!("マクロ {id} を読めません: {e}"),
            }
        }
        MacroListResult { macros }
    }

    fn get_macro(&self, id: &str) -> Result<MacroGetResult, ErrorBody> {
        let approvals = self.store.load_approvals();
        let m = load_macro(&self.store, &approvals, id)
            .map_err(io_err)?
            .ok_or_else(|| err(ErrorCode::NotFound, format!("マクロ {id} がありません")))?;
        let (_, dto) = m.parsed.map_err(|e| {
            err(
                ErrorCode::InvalidDefinition,
                format!("{id}.atmacro を読めません: {e}"),
            )
        })?;
        Ok(MacroGetResult {
            definition: dto,
            revision: m.revision,
            status: m.status,
        })
    }

    /// GUI から来たマクロを検証する（core のスキーマ ＋ custom の呼び先と引数 ＋ call_macro の呼び先）。
    /// 呼び先のアクション・マクロの情報（承認ダイアログ用）も返す。
    fn validate_macro(&self, dto: &MacroDto) -> Result<(Vec<ActionDetail>, Vec<CalledMacro>), ErrorBody> {
        let v = serde_json::to_value(dto).map_err(|e| err(ErrorCode::Internal, e.to_string()))?;
        let mac = parse_macro(&v).map_err(|e| err(ErrorCode::InvalidParams, e))?;
        let approvals = self.store.load_approvals();

        // 呼び先のマクロ（保存済みのファイル）。存在・循環・深さを確かめる
        let mut called = Vec::new();
        let callees = resolve_calls(&mac, |id| {
            let m = load_macro(&self.store, &approvals, id)
                .map_err(io_err)?
                .ok_or_else(|| {
                    err(
                        ErrorCode::InvalidParams,
                        format!("呼び先のマクロ {id} がありません"),
                    )
                })?;
            let (callee, _) = m.parsed.map_err(|e| {
                err(
                    ErrorCode::InvalidParams,
                    format!("呼び先のマクロ {id} を読めません: {e}"),
                )
            })?;
            called.push(CalledMacro {
                id: callee.id.clone(),
                name: callee.name.clone(),
                status: m.status,
                content: Some(String::from_utf8_lossy(&m.bytes).into_owned()),
            });
            Ok(callee)
        })
        .map_err(|e: CallError<ErrorBody>| {
            let message = e.graph_message();
            match e {
                CallError::Lookup(e) => e,
                _ => err(ErrorCode::InvalidParams, message.unwrap_or_default()),
            }
        })?;

        let mut details: Vec<ActionDetail> = Vec::new();
        // このマクロの custom は引数まで確かめる。呼び先の custom は、承認ダイアログに出すだけ（保存時に確かめてある）
        for action_id in mac.custom_action_ids() {
            let a = inspect_action(&self.store, &approvals, &action_id)
                .map_err(io_err)?
                .ok_or_else(|| {
                    err(
                        ErrorCode::InvalidParams,
                        format!("アクション {action_id} がありません"),
                    )
                })?;
            let def = a.def.as_ref().map_err(|e| {
                err(
                    ErrorCode::InvalidParams,
                    format!("アクション {action_id} を読めません: {e}"),
                )
            })?;
            for (i, action) in mac.actions.iter().enumerate() {
                if let atelier_core::macros::Action::Custom { action: aid, params } = action
                    && *aid == action_id
                {
                    check_custom_params(def, params, &format!("actions[{i}]"))
                        .map_err(|e| err(ErrorCode::InvalidParams, e))?;
                }
            }
            details.push(action_detail(&action_id, &a, &self.store.action_dir(&action_id)));
        }
        for action_id in callees.iter().flat_map(Macro::custom_action_ids) {
            if details.iter().any(|d| d.id == action_id) {
                continue;
            }
            if let Some(a) = inspect_action(&self.store, &approvals, &action_id).map_err(io_err)? {
                details.push(action_detail(&action_id, &a, &self.store.action_dir(&action_id)));
            }
        }
        Ok((details, called))
    }

    /// このマクロを直接呼んでいるマクロ。
    fn callers_of(&self, macro_id: &str) -> Vec<String> {
        let approvals = self.store.load_approvals();
        self.store
            .macro_ids()
            .into_iter()
            .filter(|mid| mid != macro_id)
            .filter(|mid| {
                matches!(
                    load_macro(&self.store, &approvals, mid),
                    Ok(Some(LoadedMacro { parsed: Ok((ref m, _)), .. }))
                        if m.called_macro_ids().iter().any(|c| c == macro_id)
                )
            })
            .collect()
    }

    fn new_plan_id() -> Result<String, ErrorBody> {
        let token = atelier_ipc::auth::generate_token()
            .map_err(|e| err(ErrorCode::Internal, format!("plan_id を作れません: {e}")))?;
        Ok(token[..32].to_string())
    }

    fn insert_plan(&mut self, kind: PlanKind) -> Result<String, ErrorBody> {
        let now = Instant::now();
        self.plans.retain(|_, p| p.expires > now);
        let id = Self::new_plan_id()?;
        self.plans.insert(
            id.clone(),
            Plan {
                kind,
                expires: now + self.plan_ttl,
            },
        );
        Ok(id)
    }

    /// 計画を取り出す（1回きり。失敗しても戻さない）。
    fn take_plan(&mut self, plan_id: &str) -> Result<PlanKind, ErrorBody> {
        let expired = || {
            err(
                ErrorCode::PlanExpired,
                "plan_id が無効です（失効・使用済み・未知）。plan からやり直してください",
            )
        };
        let plan = self.plans.remove(plan_id).ok_or_else(expired)?;
        if Instant::now() >= plan.expires {
            return Err(expired());
        }
        Ok(plan.kind)
    }

    fn plan_macro(&mut self, p: MacroPlanParams) -> Result<MacroPlanResult, ErrorBody> {
        let approvals = self.store.load_approvals();
        let (op, id, base_revision, after, (actions, macros), before) = match p {
            MacroPlanParams::Create { definition } => {
                let details = self.validate_macro(&definition)?;
                if self.store.read_macro(&definition.id).map_err(io_err)?.is_some() {
                    return Err(err(
                        ErrorCode::Conflict,
                        format!("マクロ {} は既にあります", definition.id),
                    ));
                }
                let after = render_macro_file(&definition);
                (MacroOp::Create, definition.id, None, Some(after), details, None)
            }
            MacroPlanParams::Update {
                definition,
                base_revision,
            } => {
                let details = self.validate_macro(&definition)?;
                let cur = self.current_for_change(&approvals, &definition.id, &base_revision)?;
                let after = render_macro_file(&definition);
                (
                    MacroOp::Update,
                    definition.id,
                    Some(base_revision),
                    Some(after),
                    details,
                    Some(cur),
                )
            }
            MacroPlanParams::Delete { id, base_revision } => {
                let cur = self.current_for_change(&approvals, &id, &base_revision)?;
                (
                    MacroOp::Delete,
                    id,
                    Some(base_revision),
                    None,
                    (Vec::new(), Vec::new()),
                    Some(cur),
                )
            }
        };
        let plan_id = self.insert_plan(PlanKind::Macro {
            op,
            id: id.clone(),
            base_revision: base_revision.clone(),
            after: after.clone(),
        })?;
        let used_by = match op {
            MacroOp::Delete => self.callers_of(&id),
            _ => Vec::new(),
        };
        Ok(MacroPlanResult {
            plan_id,
            op,
            id,
            base_revision,
            expires_in_ms: self.plan_ttl.as_millis() as u64,
            before,
            after,
            actions,
            macros,
            used_by,
        })
    }

    /// update / delete の前提: ファイルがあり、revision が GUI の思っているものと同じ。今の全文を返す。
    fn current_for_change(
        &self,
        approvals: &Approvals,
        id: &str,
        base_revision: &str,
    ) -> Result<String, ErrorBody> {
        let cur = load_macro(&self.store, approvals, id)
            .map_err(io_err)?
            .ok_or_else(|| err(ErrorCode::NotFound, format!("マクロ {id} がありません")))?;
        if cur.revision != base_revision {
            return Err(err(
                ErrorCode::Conflict,
                format!("マクロ {id} は読み込んだ後に変更されています（revision が違います）"),
            ));
        }
        Ok(String::from_utf8_lossy(&cur.bytes).into_owned())
    }

    fn apply_macro(&mut self, plan_id: &str) -> Result<MacroApplyResult, ErrorBody> {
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
        self.commit_macro(op, id, base_revision, after)
    }

    /// 取り出した計画を書く（`macro.apply` と、承認された `macro.request_apply` の両方がここを通る）。
    fn commit_macro(
        &mut self,
        op: MacroOp,
        id: String,
        base_revision: Option<String>,
        after: Option<String>,
    ) -> Result<MacroApplyResult, ErrorBody> {
        // plan の後にファイルが変わっていないか
        let current = self
            .store
            .read_macro(&id)
            .map_err(io_err)?
            .map(|b| sha256_hex(&b));
        if current != base_revision {
            return Err(err(
                ErrorCode::Conflict,
                format!("マクロ {id} が plan の後に変わりました。plan からやり直してください"),
            ));
        }

        let mut approvals = self.store.load_approvals();
        let revision = match &after {
            Some(text) => {
                // 先にファイル、後で承認記録（途中で落ちても「未承認」になるだけで、未承認のものが動くことは無い）
                self.store.write_macro(&id, text.as_bytes()).map_err(io_err)?;
                let rev = sha256_hex(text.as_bytes());
                approvals.macros.insert(
                    id.clone(),
                    MacroApproval {
                        sha256: rev.clone(),
                        approved_at: now_unix(),
                    },
                );
                self.store.save_approvals(&approvals).map_err(io_err)?;
                Some(rev)
            }
            None => {
                // 先に承認記録を消し、後でファイル（同じく、途中で落ちても動くものは増えない）
                approvals.macros.remove(&id);
                self.store.save_approvals(&approvals).map_err(io_err)?;
                self.store.delete_macro(&id).map_err(io_err)?;
                None
            }
        };
        log::info!("マクロ {id} を {op:?} しました（承認済み）");
        self.broadcaster.send(&Event::MacroChanged(MacroChanged {
            id: id.clone(),
            change: match op {
                MacroOp::Create => MacroChangeKind::Created,
                MacroOp::Update => MacroChangeKind::Updated,
                MacroOp::Delete => MacroChangeKind::Deleted,
            },
            revision: revision.clone(),
        }));
        Ok(MacroApplyResult { op, id, revision })
    }

    // --- ユーザー定義アクション -----------------------------------------

    fn list_actions(&self) -> ActionListResult {
        let approvals = self.store.load_approvals();
        let mut actions = Vec::new();
        for id in self.store.action_ids() {
            match inspect_action(&self.store, &approvals, &id) {
                Ok(Some(a)) => {
                    let d = action_detail(&id, &a, &self.store.action_dir(&id));
                    actions.push(ActionSummary {
                        id: d.id,
                        name: d.name,
                        description: d.description,
                        status: d.status,
                        hash: d.hash,
                        message: d.message,
                    });
                }
                Ok(None) => {}
                Err(e) => log::warn!("アクション {id} を読めません: {e}"),
            }
        }
        ActionListResult { actions }
    }

    fn inspect(&self, id: &str) -> Result<InspectedAction, ErrorBody> {
        let approvals = self.store.load_approvals();
        inspect_action(&self.store, &approvals, id)
            .map_err(io_err)?
            .ok_or_else(|| err(ErrorCode::NotFound, format!("アクション {id} がありません")))
    }

    fn get_action(&self, id: &str) -> Result<ActionGetResult, ErrorBody> {
        let a = self.inspect(id)?;
        Ok(ActionGetResult {
            action: action_detail(id, &a, &self.store.action_dir(id)),
        })
    }

    /// このアクションを呼んでいるマクロ。
    fn used_by(&self, action_id: &str) -> Vec<String> {
        let approvals = self.store.load_approvals();
        self.store
            .macro_ids()
            .into_iter()
            .filter(|mid| {
                matches!(
                    load_macro(&self.store, &approvals, mid),
                    Ok(Some(LoadedMacro { parsed: Ok((ref m, _)), .. }))
                        if m.custom_action_ids().iter().any(|a| a == action_id)
                )
            })
            .collect()
    }

    fn plan_action(&mut self, p: ActionPlanParams) -> Result<ActionPlanResult, ErrorBody> {
        let a = self.inspect(&p.id)?;
        if p.op == ActionOp::Approve
            && let Err(e) = &a.def
        {
            return Err(err(ErrorCode::InvalidDefinition, e.clone()));
        }
        let hash = a.scan.hash.clone();
        let plan_id = self.insert_plan(PlanKind::Action {
            op: p.op,
            id: p.id.clone(),
            hash: hash.clone(),
        })?;
        Ok(ActionPlanResult {
            plan_id,
            op: p.op,
            hash,
            expires_in_ms: self.plan_ttl.as_millis() as u64,
            action: action_detail(&p.id, &a, &self.store.action_dir(&p.id)),
            used_by: self.used_by(&p.id),
            id: p.id,
        })
    }

    fn apply_action(&mut self, plan_id: &str) -> Result<ActionApplyResult, ErrorBody> {
        let PlanKind::Action { op, id, hash } = self.take_plan(plan_id)? else {
            return Err(err(
                ErrorCode::PlanExpired,
                "この plan_id はアクションの計画ではありません。plan からやり直してください",
            ));
        };
        let changed = || {
            err(
                ErrorCode::Conflict,
                format!("アクション {id} のファイルが plan の後に変わりました。plan からやり直してください"),
            )
        };
        let approvals = self.store.load_approvals();
        let a = inspect_action(&self.store, &approvals, &id)
            .map_err(io_err)?
            .ok_or_else(changed)?;
        if a.scan.hash != hash {
            return Err(changed());
        }
        let mut approvals = approvals;
        let status = match op {
            ActionOp::Approve => {
                if let Err(e) = &a.def {
                    return Err(err(ErrorCode::InvalidDefinition, e.clone()));
                }
                approvals.actions.insert(
                    id.clone(),
                    ActionApproval {
                        sha256: hash,
                        files: a
                            .scan
                            .files
                            .iter()
                            .map(|f| (f.path.clone(), f.sha256.clone()))
                            .collect(),
                        approved_at: now_unix(),
                    },
                );
                self.store.save_approvals(&approvals).map_err(io_err)?;
                ApprovalStatus::Approved
            }
            ActionOp::Remove => {
                approvals.actions.remove(&id);
                self.store.save_approvals(&approvals).map_err(io_err)?;
                self.store.remove_action_dir(&id).map_err(io_err)?;
                ApprovalStatus::Removed
            }
        };
        log::info!("アクション {id} を {op:?} しました");
        self.broadcaster.send(&Event::ActionChanged(ActionChanged {
            id: id.clone(),
            status,
            message: None,
        }));
        Ok(ActionApplyResult { op, id, status })
    }
}
