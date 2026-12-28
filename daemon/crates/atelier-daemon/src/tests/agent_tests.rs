//! CLI・AI エージェント連携（承認キュー・ガードレール・監査ログ・CLI の undo / redo）。偽キーボードだけを使う。
//! 通知は `RecordingNotifier`（記録するだけ）なので、デスクトップには何も出ない。

use std::sync::mpsc::Receiver;
use std::time::{Duration, Instant};

use super::*;
use crate::audit::AuditLog;
use crate::history::HistoryService;
use crate::macros::tests::TempDir;
use crate::notify::RecordingNotifier;
use atelier_ipc::server::{Connection, Incoming};

struct Env {
    app: App,
    st: Arc<Mutex<FakeState>>,
    events: Receiver<String>,
    notes: RecordingNotifier,
    tmp: TempDir,
}

impl Env {
    fn new() -> Self {
        Self::with(keyboard_state())
    }

    fn with(st: Arc<Mutex<FakeState>>) -> Self {
        let tmp = TempDir::new("app-agent");
        let shared = Shared::default();
        shared.0.lock().unwrap().devices =
            vec![(FakeBackend::raw_hid_info("/dev/hidraw7"), Some(st.clone()))];
        let broadcaster = Broadcaster::default();
        let notes = RecordingNotifier::default();
        let mut app = App::new(Box::new(shared), broadcaster.clone())
            .with_history(HistoryService::load(tmp.path().to_path_buf()))
            .with_audit(AuditLog::new(tmp.path().to_path_buf()))
            .with_notifier(Box::new(notes.clone()));
        app.rescan(true);
        assert_eq!(app.status().status, KeyboardState::Connected);
        let events = broadcaster.subscribe();
        st.lock().unwrap().commands.clear();
        Self {
            app,
            st,
            events,
            notes,
            tmp,
        }
    }

    /// 要求を投げる。応答の受け口（待たされたなら空のまま）を返す。
    fn send(&mut self, request: Request, caller: Caller) -> Receiver<String> {
        let (conn, rx) = Connection::pair();
        self.app.dispatch(Incoming {
            conn,
            id: 7,
            request,
            caller,
        });
        rx
    }

    fn call(&mut self, request: Request, caller: Caller) -> Result<Value, ErrorBody> {
        let rx = self.send(request, caller);
        let line = rx.try_recv().expect("その場で応答が返るはず");
        Response::decode(&line).unwrap().outcome
    }

    fn pending(&mut self) -> Vec<PendingDto> {
        let v = self.app.handle(Request::ApprovalList).unwrap();
        serde_json::from_value::<ApprovalListResult>(v).unwrap().pending
    }

    fn history(&mut self) -> HistoryListResult {
        serde_json::from_value(self.app.handle(Request::HistoryList).unwrap()).unwrap()
    }

    fn audit(&self) -> Vec<AuditEntry> {
        AuditLog::new(self.tmp.path().to_path_buf()).list(None, None)
    }

    fn events(&self) -> Vec<Event> {
        self.events
            .try_iter()
            .map(|l| Event::decode(&l).unwrap())
            .collect()
    }

    fn keycode(&self, layer: u8, row: u8, col: u8) -> u16 {
        self.st.lock().unwrap().keycode(layer, row, col)
    }
}

fn apply_params(changes: Vec<ApplyChange>) -> ApplyParams {
    ApplyParams {
        changes,
        command: Some("keymap apply km.yaml".into()),
        ..Default::default()
    }
}

fn apply_req(changes: Vec<ApplyChange>) -> Request {
    Request::KeymapApply(apply_params(changes))
}

fn response_of(rx: &Receiver<String>) -> Result<Value, ErrorBody> {
    Response::decode(&rx.try_recv().expect("応答があるはず"))
        .unwrap()
        .outcome
}

fn dry(mut p: ApplyParams) -> Request {
    p.dry_run = Some(true);
    Request::KeymapApply(p)
}

/// 配列図のあるキーを全部 KC_NO にする案（わざと壊す案）。
fn all_no() -> Vec<ApplyChange> {
    // keyboard_state(): layer 0 = A B C / LCTL NO ENT。(1,1) は配列図に無い
    vec![
        change(0, 0, 0, 0, 0x04),
        change(0, 0, 1, 0, 0x05),
        change(0, 0, 2, 0, 0x06),
        change(0, 1, 0, 0, 0xE0),
        change(0, 1, 2, 0, 0x28),
    ]
}

// ---------------------------------------------------------------------------
// ガードレール（G2〜G5）
// ---------------------------------------------------------------------------

#[test]
fn dry_run_reports_guard_findings_without_writing() {
    let mut env = Env::new();
    let r = env
        .call(dry(apply_params(all_no())), Caller::cli_agent())
        .unwrap();
    let r: ApplyResult = serde_json::from_value(r).unwrap();
    assert_eq!(r.dry_run, Some(true));
    let g = r.guard.unwrap();
    assert!(g.blocked && g.approval_required);
    assert!(g.findings.iter().any(|f| f.guard == "G3" && f.blocking), "{g:?}");
    assert_eq!(r.changes.len(), 5);
    assert!(r.changes.iter().all(|c| !c.written));
    // 何も書いていない・承認待ちにも入っていない
    assert_eq!(env.st.lock().unwrap().set_keycode_count, 0);
    assert!(env.pending().is_empty());
}

#[test]
fn agent_apply_that_breaks_escape_keys_is_rejected_at_once() {
    let mut env = Env::new();
    let e = env.call(apply_req(all_no()), Caller::cli_agent()).unwrap_err();
    assert_eq!(e.code, ErrorCode::GuardrailBlocked);
    let data: GuardrailData = serde_json::from_value(e.data.unwrap()).unwrap();
    assert!(data.findings.iter().any(|f| f.code == "escape_keys_missing"));
    assert_eq!(env.st.lock().unwrap().set_keycode_count, 0);
    assert!(env.pending().is_empty(), "承認待ちにも入らない");
    assert!(env.notes.0.lock().unwrap().is_empty(), "通知も出さない");
    let log = env.audit();
    assert_eq!(log.len(), 1);
    assert_eq!(log[0].result, AuditResult::Blocked);
    assert_eq!(log[0].caller, HistorySource::Agent);
}

#[test]
fn qk_boot_is_rejected_for_everyone_and_other_dangerous_keys_depend_on_caller() {
    let mut env = Env::new();
    let boot = vec![change(0, 1, 1 - 1, 0x7C00, 0xE0)];
    // エージェント: ガードレールで止まる
    assert_eq!(
        env.call(apply_req(boot.clone()), Caller::cli_agent())
            .unwrap_err()
            .code,
        ErrorCode::GuardrailBlocked
    );
    // 対話的な CLI も QK_BOOT は止まる（GUI と同じ）
    assert_eq!(
        env.call(apply_req(boot.clone()), Caller::cli_interactive())
            .unwrap_err()
            .code,
        ErrorCode::GuardrailBlocked
    );
    // GUI は従来どおり forbidden_keycode
    assert_eq!(
        env.call(apply_req(boot), Caller::gui()).unwrap_err().code,
        ErrorCode::ForbiddenKeycode
    );
    // QK_CLEAR_EEPROM: エージェントは止まり、対話的な CLI は警告つきで書ける
    let clear = vec![change(0, 1, 0, 0x7C03, 0xE0)];
    assert_eq!(
        env.call(apply_req(clear.clone()), Caller::cli_agent())
            .unwrap_err()
            .code,
        ErrorCode::GuardrailBlocked
    );
    let ok: ApplyResult =
        serde_json::from_value(env.call(apply_req(clear), Caller::cli_interactive()).unwrap()).unwrap();
    let g = ok.guard.unwrap();
    assert!(!g.blocked);
    assert!(g.findings.iter().any(|f| f.guard == "G4" && !f.blocking), "{g:?}");
    assert_eq!(env.keycode(0, 1, 0), 0x7C03);
}

/// 5 行 × 6 列（30 キー）の偽キーボード。
fn big_board() -> Arc<Mutex<FakeState>> {
    let rows: Vec<String> = (0..5)
        .map(|r| {
            let keys: Vec<String> = (0..6).map(|c| format!("\"{r},{c}\"")).collect();
            format!("[{}]", keys.join(","))
        })
        .collect();
    let json = format!(
        r#"{{"name":"Big","matrix":{{"rows":5,"cols":6}},"layouts":{{"keymap":[{}]}}}}"#,
        rows.join(",")
    );
    let mut st = FakeState::new(1, 5, 6, &json);
    for i in 0..30u8 {
        // A〜Z, Enter, Esc, Bspc, Tab
        let kc = if i < 26 {
            0x04 + u16::from(i)
        } else {
            [0x28, 0x29, 0x2A, 0x2B][usize::from(i - 26)]
        };
        st.set(0, i / 6, i % 6, kc);
    }
    Arc::new(Mutex::new(st))
}

#[test]
fn twenty_five_changes_are_refused_for_agents_and_only_warned_for_humans() {
    let mut env = Env::with(big_board());
    // 英字 25 個を KC_SPC に（脱出経路の検査にも掛かるが、G5 も出ること）
    let changes: Vec<ApplyChange> = (0..25u8)
        .map(|i| change(0, i / 6, i % 6, 0x2C, 0x04 + u16::from(i)))
        .collect();
    let e = env
        .call(apply_req(changes.clone()), Caller::cli_agent())
        .unwrap_err();
    assert_eq!(e.code, ErrorCode::GuardrailBlocked);
    let data: GuardrailData = serde_json::from_value(e.data.unwrap()).unwrap();
    assert!(
        data.findings.iter().any(|f| f.code == "too_many_changes"),
        "{data:?}"
    );
    // 24 個ならこの検査は通る（G3 は別の話なので、非ブロックの変更で確かめる）
    let ok24: Vec<ApplyChange> = (0..24u8)
        .map(|i| change(0, i / 6, i % 6, 0x04 + u16::from(i), 0x04 + u16::from(i)))
        .collect();
    let r: ApplyResult =
        serde_json::from_value(env.call(dry(apply_params(ok24)), Caller::cli_agent()).unwrap()).unwrap();
    assert!(!r.guard.unwrap().blocked);
    // 人（対話的）は 25 個でも書ける（G3 は警告になる）
    let human: ApplyResult =
        serde_json::from_value(env.call(apply_req(changes), Caller::cli_interactive()).unwrap()).unwrap();
    let g = human.guard.unwrap();
    assert!(!g.blocked);
    assert!(g.findings.iter().all(|f| f.guard != "G5"));
    assert_eq!(env.keycode(0, 1, 0), 0x2C);
}

#[test]
fn base_revision_mismatch_is_a_conflict_and_writes_nothing() {
    let mut env = Env::new();
    let km: KeymapResult = serde_json::from_value(env.app.handle(Request::KeymapGet).unwrap()).unwrap();
    let rev = km.revision.expect("revision がある");
    assert_eq!(rev.len(), 16);
    // 実機を外から変える（Vial など）
    env.st.lock().unwrap().set(0, 0, 0, 0x2C);
    let mut p = apply_params(vec![change(0, 0, 1, 0x07, 0x05)]);
    p.base_revision = Some(rev.clone());
    let e = env
        .call(Request::KeymapApply(p.clone()), Caller::cli_interactive())
        .unwrap_err();
    assert_eq!(e.code, ErrorCode::Conflict);
    assert_eq!(e.data.as_ref().unwrap()["revision_mismatch"], true);
    assert_eq!(env.keycode(0, 0, 1), 0x05);
    // 読み直した revision なら通る
    let km: KeymapResult = serde_json::from_value(env.app.handle(Request::KeymapGet).unwrap()).unwrap();
    assert_ne!(km.revision.as_deref(), Some(rev.as_str()));
    p.base_revision = km.revision;
    env.call(Request::KeymapApply(p), Caller::cli_interactive())
        .unwrap();
    assert_eq!(env.keycode(0, 0, 1), 0x07);
}

// ---------------------------------------------------------------------------
// 承認キュー（G7）
// ---------------------------------------------------------------------------

/// 承認待ちに入れて、受け口と承認 ID を返す。
fn queue_one(env: &mut Env) -> (Receiver<String>, String) {
    let rx = env.send(apply_req(vec![change(0, 1, 0, 0x2C, 0xE0)]), Caller::cli_agent());
    assert!(rx.try_recv().is_err(), "承認されるまで応答しない");
    let pending = env.pending();
    assert_eq!(pending.len(), 1);
    (rx, pending[0].id.clone())
}

#[test]
fn agent_apply_waits_for_approval_then_writes_with_agent_source() {
    let mut env = Env::new();
    let (rx, id) = queue_one(&mut env);
    // まだ書いていない
    assert_eq!(env.keycode(0, 1, 0), 0xE0);
    // 通知と承認待ちイベント
    assert_eq!(env.notes.0.lock().unwrap().len(), 1);
    assert!(env.notes.0.lock().unwrap()[0].1.contains("1 キー"));
    let created: Vec<PendingDto> = env
        .events()
        .into_iter()
        .filter_map(|e| match e {
            Event::ApprovalCreated(p) => Some(p),
            _ => None,
        })
        .collect();
    assert_eq!(created.len(), 1);
    assert_eq!(created[0].source, HistorySource::Agent);
    assert_eq!(
        created[0].changes,
        vec![KeyDiff {
            layer: 0,
            row: 1,
            col: 0,
            before: 0xE0,
            after: 0x2C
        }]
    );
    assert_eq!(created[0].command, "keymap apply km.yaml");

    // GUI が承認する
    let r: ApprovalResolved = serde_json::from_value(
        env.app
            .handle_as(
                Request::ApprovalApprove(ApprovalIdParams { id: id.clone() }),
                Caller::gui(),
            )
            .unwrap(),
    )
    .unwrap();
    assert_eq!(r.outcome, ApprovalOutcome::Approved);
    assert_eq!(env.keycode(0, 1, 0), 0x2C);
    // 待っていた CLI に結果が返る
    let result: ApplyResult = serde_json::from_value(response_of(&rx).unwrap()).unwrap();
    assert_eq!(result.approval_id.as_deref(), Some(id.as_str()));
    assert_eq!(result.history_id, Some(1));
    // 履歴: source = agent、承認 ID つき
    let h = env.history();
    assert_eq!(h.entries.len(), 1);
    assert_eq!(h.entries[0].source, HistorySource::Agent);
    assert_eq!(h.entries[0].approval.as_deref(), Some(id.as_str()));
    // 監査ログ
    let log = env.audit();
    assert_eq!(log.len(), 1);
    assert_eq!(
        (log[0].result, log[0].approval),
        (AuditResult::Ok, AuditApproval::Approved)
    );
    assert_eq!(log[0].history_id, Some(1));
    assert_eq!(log[0].caller, HistorySource::Agent);
    assert_eq!(log[0].changed_count, 1);
    // イベント: 解決・履歴（source つき）
    let events = env.events();
    assert!(
        events
            .iter()
            .any(|e| matches!(e, Event::ApprovalResolved(r) if r.outcome == ApprovalOutcome::Approved))
    );
    assert!(events.iter().any(|e| matches!(e, Event::HistoryChanged(h) if h.source == Some(HistorySource::Agent) && h.changed_count == Some(1))));
    assert!(env.pending().is_empty());
}

#[test]
fn reject_answers_the_waiting_cli_and_writes_nothing() {
    let mut env = Env::new();
    let (rx, id) = queue_one(&mut env);
    env.app
        .handle_as(Request::ApprovalReject(ApprovalIdParams { id }), Caller::gui())
        .unwrap();
    assert_eq!(response_of(&rx).unwrap_err().code, ErrorCode::ApprovalRejected);
    assert_eq!(env.keycode(0, 1, 0), 0xE0);
    assert_eq!(env.st.lock().unwrap().set_keycode_count, 0);
    let log = env.audit();
    assert_eq!(
        (log[0].result, log[0].approval),
        (AuditResult::Rejected, AuditApproval::Rejected)
    );
    assert!(env.history().entries.is_empty());
}

#[test]
fn unanswered_request_waits_until_the_deadline_and_then_expires() {
    // GUI が閉じている（誰も承認しない）間は待ち続け、期限で却下扱いになる
    let mut env = Env::new();
    let (rx, _id) = queue_one(&mut env);
    env.app.expire_approvals(Instant::now() + Duration::from_secs(60));
    assert!(rx.try_recv().is_err(), "期限前は待ち続ける");
    assert_eq!(env.pending().len(), 1);
    env.app
        .expire_approvals(Instant::now() + Duration::from_secs(121));
    assert_eq!(response_of(&rx).unwrap_err().code, ErrorCode::ApprovalTimeout);
    assert!(env.pending().is_empty());
    assert_eq!(env.keycode(0, 1, 0), 0xE0);
    assert_eq!(env.audit()[0].result, AuditResult::Expired);
    assert!(
        env.events()
            .iter()
            .any(|e| matches!(e, Event::ApprovalResolved(r) if r.outcome == ApprovalOutcome::Expired))
    );
}

#[test]
fn wait_secs_sets_the_deadline() {
    let mut env = Env::new();
    let mut p = apply_params(vec![change(0, 1, 0, 0x2C, 0xE0)]);
    p.wait_secs = Some(10);
    let rx = env.send(Request::KeymapApply(p), Caller::cli_agent());
    assert_eq!(env.pending()[0].expires_in_secs, 10);
    env.app.expire_approvals(Instant::now() + Duration::from_secs(11));
    assert_eq!(response_of(&rx).unwrap_err().code, ErrorCode::ApprovalTimeout);
}

#[test]
fn only_the_gui_can_approve() {
    let mut env = Env::new();
    let (_rx, id) = queue_one(&mut env);
    for caller in [Caller::cli_agent(), Caller::cli_interactive()] {
        let e = env
            .app
            .handle_as(
                Request::ApprovalApprove(ApprovalIdParams { id: id.clone() }),
                caller,
            )
            .unwrap_err();
        assert_eq!(e.code, ErrorCode::PermissionDenied);
    }
    assert_eq!(env.pending().len(), 1);
    assert_eq!(env.keycode(0, 1, 0), 0xE0);
}

#[test]
fn approving_after_the_keyboard_changed_fails_without_writing() {
    let mut env = Env::new();
    let (rx, id) = queue_one(&mut env);
    env.st.lock().unwrap().set(0, 1, 0, 0x2D); // 承認待ちの間に実機が変わった
    let r: ApprovalResolved = serde_json::from_value(
        env.app
            .handle_as(Request::ApprovalApprove(ApprovalIdParams { id }), Caller::gui())
            .unwrap(),
    )
    .unwrap();
    assert_eq!(r.outcome, ApprovalOutcome::Failed);
    assert_eq!(response_of(&rx).unwrap_err().code, ErrorCode::Conflict);
    assert_eq!(env.keycode(0, 1, 0), 0x2D);
}

#[test]
fn a_cli_that_went_away_is_dropped_and_not_written() {
    let mut env = Env::new();
    let (conn, _rx) = Connection::pair();
    env.app.dispatch(Incoming {
        conn: conn.clone(),
        id: 1,
        request: apply_req(vec![change(0, 1, 0, 0x2C, 0xE0)]),
        caller: Caller::cli_agent(),
    });
    assert_eq!(env.pending().len(), 1);
    conn.close();
    env.app.drop_dead_approvals();
    assert!(env.pending().is_empty());
    assert_eq!(env.keycode(0, 1, 0), 0xE0);
}

#[test]
fn interactive_cli_and_gui_write_at_once_without_approval() {
    let mut env = Env::new();
    let r: ApplyResult = serde_json::from_value(
        env.call(
            apply_req(vec![change(0, 1, 0, 0x2C, 0xE0)]),
            Caller::cli_interactive(),
        )
        .unwrap(),
    )
    .unwrap();
    assert!(r.changes[0].written);
    assert_eq!(r.approval_id, None);
    assert!(env.pending().is_empty());
    let r: ApplyResult = serde_json::from_value(
        env.call(apply_req(vec![change(0, 1, 0, 0x2D, 0x2C)]), Caller::gui())
            .unwrap(),
    )
    .unwrap();
    assert!(r.guard.is_none(), "GUI にはガードレールの検査を付けない");
    let h = env.history();
    assert_eq!(h.entries[0].source, HistorySource::Cli);
    assert_eq!(h.entries[1].source, HistorySource::Gui);
    // GUI からの書き込みも同じ監査ログに入る
    let log = env.audit();
    assert_eq!(log.len(), 2);
    assert_eq!(
        (log[0].caller, log[0].approval),
        (HistorySource::Cli, AuditApproval::NotRequired)
    );
    assert_eq!(log[1].caller, HistorySource::Gui);
}

#[test]
fn agent_session_env_makes_an_interactive_cli_agentic() {
    let mut env = Env::new();
    let caller = Caller {
        agent_session: true,
        ..Caller::cli_interactive()
    };
    assert!(caller.is_agentic());
    let rx = env.send(apply_req(vec![change(0, 1, 0, 0x2C, 0xE0)]), caller);
    assert!(rx.try_recv().is_err());
    assert_eq!(env.pending().len(), 1);
}

#[test]
fn cli_set_key_goes_through_apply_and_approval() {
    let mut env = Env::new();
    let rx = env.send(
        Request::KeymapSetKey(SetKeyParams {
            layer: 0,
            row: 1,
            col: 0,
            keycode: 0x2C,
            expected: 0xE0,
        }),
        Caller::cli_agent(),
    );
    assert!(rx.try_recv().is_err());
    assert_eq!(env.pending()[0].command, "keymap.set_key");
    assert_eq!(env.keycode(0, 1, 0), 0xE0);
}

#[test]
fn macro_writes_from_the_cli_are_refused() {
    let mut env = Env::new();
    // 非対話の `macro.test` は、承認を経る `macro.request_test` を使わせる
    let test = Request::MacroTest(IdParams { id: "x".into() });
    assert_eq!(
        env.call(test, Caller::cli_agent()).unwrap_err().code,
        ErrorCode::PermissionDenied
    );
    // .atpack の取り込みも同じ（承認ダイアログを飛ばして未承認のものを置けてしまうため）
    let import = Request::BundleImport(BundleImportParams {
        pack: serde_json::json!({"format": 1}),
        resolutions: Vec::new(),
    });
    for caller in [Caller::cli_interactive(), Caller::cli_agent()] {
        assert_eq!(
            env.call(import.clone(), caller).unwrap_err().code,
            ErrorCode::PermissionDenied
        );
    }
    // ひな形づくり（action.create）も同じ
    let create = Request::ActionCreate(ActionCreateParams {
        id: "x".into(),
        name: "x".into(),
        description: None,
    });
    for caller in [Caller::cli_interactive(), Caller::cli_agent()] {
        assert_eq!(
            env.call(create.clone(), caller).unwrap_err().code,
            ErrorCode::PermissionDenied
        );
    }
}

// ---------------------------------------------------------------------------
// CLI の undo / redo
// ---------------------------------------------------------------------------

#[test]
fn agent_undo_writes_at_once_but_agent_redo_needs_approval() {
    let mut env = Env::new();
    env.call(
        apply_req(vec![change(0, 1, 0, 0x2C, 0xE0)]),
        Caller::cli_interactive(),
    )
    .unwrap();
    assert_eq!(env.keycode(0, 1, 0), 0x2C);
    // 非対話の Undo は承認なしで書く
    let undo = Request::HistoryUndoNow(CommandParams::default());
    let r: HistoryWriteResult = serde_json::from_value(env.call(undo, Caller::cli_agent()).unwrap()).unwrap();
    assert_eq!(r.cursor, 0);
    assert_eq!(r.changes.len(), 1);
    assert_eq!(env.keycode(0, 1, 0), 0xE0);
    assert!(env.pending().is_empty());
    // 履歴は新しい項目を足さず、現在地が動いただけ（Redo 側が残る）
    let h = env.history();
    assert_eq!((h.cursor, h.entries.len()), (0, 1));
    let log = env.audit();
    assert_eq!(log.last().unwrap().command, "history.undo_now");
    assert_eq!(log.last().unwrap().caller, HistorySource::Agent);

    // 非対話の Redo は承認待ち
    let redo = Request::HistoryRedoNow(CommandParams::default());
    let rx = env.send(redo, Caller::cli_agent());
    assert!(rx.try_recv().is_err());
    assert_eq!(env.keycode(0, 1, 0), 0xE0);
    let p = env.pending();
    assert_eq!(p[0].method, "history.redo_now");
    assert_eq!(p[0].changes.len(), 1);
    env.app
        .handle_as(
            Request::ApprovalApprove(ApprovalIdParams { id: p[0].id.clone() }),
            Caller::gui(),
        )
        .unwrap();
    let r: HistoryWriteResult = serde_json::from_value(response_of(&rx).unwrap()).unwrap();
    assert_eq!(r.cursor, 1);
    assert_eq!(env.keycode(0, 1, 0), 0x2C);
    assert_eq!(env.history().entries.len(), 1);
}

#[test]
fn interactive_redo_writes_at_once_and_undo_with_nothing_to_undo_is_not_found() {
    let mut env = Env::new();
    let e = env
        .call(
            Request::HistoryUndoNow(CommandParams::default()),
            Caller::cli_interactive(),
        )
        .unwrap_err();
    assert_eq!(e.code, ErrorCode::NotFound);
    env.call(apply_req(vec![change(0, 1, 0, 0x2C, 0xE0)]), Caller::gui())
        .unwrap();
    env.call(
        Request::HistoryUndoNow(CommandParams::default()),
        Caller::cli_interactive(),
    )
    .unwrap();
    env.call(
        Request::HistoryRedoNow(CommandParams::default()),
        Caller::cli_interactive(),
    )
    .unwrap();
    assert_eq!(env.keycode(0, 1, 0), 0x2C);
}

#[test]
fn audit_list_request_returns_entries_oldest_first() {
    let mut env = Env::new();
    env.call(apply_req(vec![change(0, 1, 0, 0x2C, 0xE0)]), Caller::gui())
        .unwrap();
    env.call(apply_req(vec![change(0, 1, 0, 0x2D, 0x2C)]), Caller::gui())
        .unwrap();
    let v = env
        .app
        .handle(Request::AuditList(AuditListParams::default()))
        .unwrap();
    let list: AuditListResult = serde_json::from_value(v).unwrap();
    assert_eq!(list.entries.len(), 2);
    assert!(list.entries[0].at <= list.entries[1].at);
}

// ---------------------------------------------------------------------------
// no_wait と approval.status（ipc.md §4.41・§4.42）
// ---------------------------------------------------------------------------

fn no_wait_apply() -> Request {
    Request::KeymapApply(ApplyParams {
        no_wait: true,
        ..apply_params(vec![change(0, 1, 0, 0x2C, 0xE0)])
    })
}

/// 応答は即時に1回だけ返る。接続の受け口も返す（二重に応答しないことを確かめるため）。
fn queue(env: &mut Env, request: Request) -> (String, Receiver<String>, Connection) {
    let (conn, rx) = Connection::pair();
    env.app.dispatch(Incoming {
        conn: conn.clone(),
        id: 7,
        request,
        caller: Caller::cli_agent(),
    });
    let v = response_of(&rx).unwrap();
    let q: QueuedResult = serde_json::from_value(v).unwrap();
    (q.queued.approval_id, rx, conn)
}

fn status_of(env: &mut Env, id: &str) -> Result<ApprovalStatusResult, ErrorBody> {
    env.call(
        Request::ApprovalStatus(ApprovalIdParams { id: id.into() }),
        Caller::cli_agent(),
    )
    .map(|v| serde_json::from_value(v).unwrap())
}

#[test]
fn no_wait_survives_disconnect_and_approval_writes_without_a_second_response() {
    let mut env = Env::new();
    let (id, rx, conn) = queue(&mut env, no_wait_apply());
    assert_eq!(env.st.lock().unwrap().set_keycode_count, 0);
    let s = status_of(&mut env, &id).unwrap();
    assert_eq!(s.state, ApprovalState::Pending);
    assert!(s.expires_in_secs.is_some_and(|n| (1..=120).contains(&n)));

    conn.close();
    env.app.drop_dead_approvals();
    assert_eq!(env.pending().len(), 1, "切れても残る");

    env.app
        .handle(Request::ApprovalApprove(ApprovalIdParams { id: id.clone() }))
        .unwrap();
    assert_eq!(env.keycode(0, 1, 0), 0x2C);
    assert!(rx.try_recv().is_err(), "二重に応答しない");
    let s = status_of(&mut env, &id).unwrap();
    assert_eq!((s.state, s.expires_in_secs), (ApprovalState::Approved, None));
}

#[test]
fn no_wait_rejected_expired_and_failed_are_recorded() {
    let mut env = Env::new();
    let (rejected, rx1, _c1) = queue(&mut env, no_wait_apply());
    env.app
        .handle(Request::ApprovalReject(ApprovalIdParams { id: rejected.clone() }))
        .unwrap();
    assert_eq!(
        status_of(&mut env, &rejected).unwrap().state,
        ApprovalState::Rejected
    );

    let (expired, rx2, _c2) = queue(&mut env, no_wait_apply());
    env.app
        .expire_approvals(Instant::now() + Duration::from_secs(121));
    assert_eq!(
        status_of(&mut env, &expired).unwrap().state,
        ApprovalState::Expired
    );

    // 承認待ちの間に実機が変わっていたら、書かずに failed
    let (failed, rx3, _c3) = queue(&mut env, no_wait_apply());
    env.st.lock().unwrap().set(0, 1, 0, 0x08);
    env.app
        .handle(Request::ApprovalApprove(ApprovalIdParams { id: failed.clone() }))
        .unwrap();
    let s = status_of(&mut env, &failed).unwrap();
    assert_eq!(s.state, ApprovalState::Failed);
    assert!(s.message.is_some());
    assert!([rx1, rx2, rx3].iter().all(|rx| rx.try_recv().is_err()));

    assert_eq!(status_of(&mut env, "p99").unwrap_err().code, ErrorCode::NotFound);
}

#[test]
fn normal_requests_are_still_cancelled_on_disconnect_and_recorded() {
    let mut env = Env::new();
    let (conn, rx) = Connection::pair();
    env.app.dispatch(Incoming {
        conn: conn.clone(),
        id: 7,
        request: apply_req(vec![change(0, 1, 0, 0x2C, 0xE0)]),
        caller: Caller::cli_agent(),
    });
    assert!(rx.try_recv().is_err(), "応答は保留");
    let id = env.pending()[0].id.clone();
    conn.close();
    env.app.drop_dead_approvals();
    assert!(env.pending().is_empty());
    assert_eq!(status_of(&mut env, &id).unwrap().state, ApprovalState::Failed);
}

#[test]
fn only_the_last_50_results_are_kept() {
    let mut env = Env::new();
    let ids: Vec<String> = (0..51)
        .map(|_| {
            let (id, ..) = queue(&mut env, no_wait_apply());
            env.app
                .handle(Request::ApprovalReject(ApprovalIdParams { id: id.clone() }))
                .unwrap();
            id
        })
        .collect();
    assert_eq!(
        status_of(&mut env, &ids[0]).unwrap_err().code,
        ErrorCode::NotFound
    );
    assert_eq!(
        status_of(&mut env, &ids[1]).unwrap().state,
        ApprovalState::Rejected
    );
    assert_eq!(
        status_of(&mut env, &ids[50]).unwrap().state,
        ApprovalState::Rejected
    );
}
