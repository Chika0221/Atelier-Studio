//! 試し打ち（ipc.md §4.38〜§4.40）。偽キーボードと、引数で進める時刻だけを使う。

use std::sync::mpsc::Receiver;
use std::time::{Duration, Instant};

use super::*;
use crate::audit::AuditLog;
use crate::history::HistoryService;
use crate::macros::tests::TempDir;
use crate::notify::RecordingNotifier;
use crate::tray::{TrayCommand, TrayTrial};
use crate::trial::TrialService;
use atelier_ipc::server::{Connection, Incoming};

struct Env {
    app: App,
    shared: Shared,
    st: Arc<Mutex<FakeState>>,
    events: Receiver<String>,
    tmp: TempDir,
}

/// 同じ設定ディレクトリでデーモンを起動する（再起動のテストにも使う）。
fn start(dir: &std::path::Path, shared: &Shared, broadcaster: &Broadcaster) -> App {
    let mut app = App::new(Box::new(shared.clone()), broadcaster.clone())
        .with_history(HistoryService::load(dir.to_path_buf()))
        .with_audit(AuditLog::new(dir.to_path_buf()))
        .with_notifier(Box::new(RecordingNotifier::default()))
        .with_trial(TrialService::load(dir.to_path_buf()));
    app.rescan(true);
    app
}

fn device(st: &Arc<Mutex<FakeState>>, path: &str) -> (DeviceInfo, Option<Arc<Mutex<FakeState>>>) {
    (FakeBackend::raw_hid_info(path), Some(st.clone()))
}

fn response_of(rx: &Receiver<String>) -> Result<Value, ErrorBody> {
    Response::decode(&rx.try_recv().expect("応答があるはず"))
        .unwrap()
        .outcome
}

fn later(secs: u64) -> Instant {
    Instant::now() + Duration::from_secs(secs)
}

/// layer0 の (0,0) A → D、(1,0) LCTL → LSFT。
fn changes() -> Vec<ApplyChange> {
    vec![change(0, 0, 0, 0x07, 0x04), change(0, 1, 0, 0xE1, 0xE0)]
}

fn trial_req(secs: u32) -> Request {
    Request::KeymapApply(ApplyParams {
        changes: changes(),
        trial_secs: Some(secs),
        ..Default::default()
    })
}

fn plain_req() -> Request {
    Request::KeymapApply(ApplyParams {
        // レイヤー 1 は安全装置（脱出経路）に掛からないので、エージェントの書き込みにも使える
        changes: vec![change(1, 0, 1, 0x08, 0x00)],
        ..Default::default()
    })
}

fn assert_trial_active(e: ErrorBody) {
    assert_eq!(e.code, ErrorCode::Conflict, "{}", e.message);
    assert!(e.message.contains("戻してから"), "{}", e.message);
    assert_eq!(e.data.unwrap()["trial_active"], true);
}

impl Env {
    fn new() -> Self {
        let tmp = TempDir::new("app-trial");
        let st = keyboard_state();
        let shared = Shared::default();
        shared.0.lock().unwrap().devices = vec![device(&st, "/dev/hidraw7")];
        let broadcaster = Broadcaster::default();
        let app = start(tmp.path(), &shared, &broadcaster);
        let events = broadcaster.subscribe();
        Self {
            app,
            shared,
            st,
            events,
            tmp,
        }
    }

    fn send(&mut self, request: Request, caller: Caller) -> Receiver<String> {
        let (conn, rx) = Connection::pair();
        self.app.dispatch(Incoming {
            conn,
            id: 1,
            request,
            caller,
        });
        rx
    }

    fn call(&mut self, request: Request, caller: Caller) -> Result<Value, ErrorBody> {
        let rx = self.send(request, caller);
        response_of(&rx)
    }

    fn start_trial(&mut self) -> ApplyResult {
        let v = self.call(trial_req(60), Caller::gui()).unwrap();
        serde_json::from_value(v).unwrap()
    }

    fn status(&mut self) -> Option<TrialStatus> {
        let v = self.app.handle(Request::TrialGet).unwrap();
        serde_json::from_value::<TrialGetResult>(v).unwrap().trial
    }

    fn history(&mut self) -> Vec<HistorySummary> {
        let v = self.app.handle(Request::HistoryList).unwrap();
        serde_json::from_value::<HistoryListResult>(v).unwrap().entries
    }

    fn audit(&self) -> Vec<AuditEntry> {
        AuditLog::new(self.tmp.path().to_path_buf()).list(None, None)
    }

    fn keys(&self) -> (u16, u16) {
        let st = self.st.lock().unwrap();
        (st.keycode(0, 0, 0), st.keycode(0, 1, 0))
    }

    fn unplug(&mut self) {
        self.shared.0.lock().unwrap().devices.clear();
        self.app.rescan(false);
    }

    fn plug(&mut self, st: &Arc<Mutex<FakeState>>, path: &str) {
        self.shared.0.lock().unwrap().devices = vec![device(st, path)];
        self.app.rescan(false);
    }

    fn record_file_exists(&self) -> bool {
        self.tmp.path().join("trial.json").exists()
    }

    fn trial_events(&self) -> Vec<Event> {
        self.events
            .try_iter()
            .map(|l| Event::decode(&l).unwrap())
            .filter(|e| {
                matches!(
                    e,
                    Event::TrialStarted(_) | Event::TrialKept(_) | Event::TrialReverted(_)
                )
            })
            .collect()
    }
}

const BEFORE: (u16, u16) = (0x04, 0xE0);
const AFTER: (u16, u16) = (0x07, 0xE1);

#[test]
fn keep_ends_the_trial_without_adding_history() {
    let mut env = Env::new();
    let r = env.start_trial();
    let status = r.trial.unwrap();
    assert_eq!(
        (status.seconds, status.remaining_secs, status.changed_count),
        (60, 60, 2)
    );
    assert_eq!(env.keys(), AFTER);
    assert!(env.record_file_exists());
    assert!(env.app.tray_state().trial == Some(TrayTrial::Running));

    env.call(Request::TrialKeep, Caller::gui()).unwrap();
    assert_eq!(env.status(), None);
    assert!(!env.record_file_exists());
    assert_eq!(env.history().len(), 1);
    assert_eq!(env.audit().last().unwrap().command, "trial.keep");
    let ev = env.trial_events();
    assert!(matches!(
        ev.as_slice(),
        [Event::TrialStarted(_), Event::TrialKept(_)]
    ));
    // 期限が過ぎても戻さない
    env.app.expire_trial(later(61));
    assert_eq!(env.keys(), AFTER);
}

#[test]
fn keep_from_the_tray_works() {
    let mut env = Env::new();
    env.start_trial();
    env.app.handle_tray(TrayCommand::KeepTrial);
    assert_eq!(env.status(), None);
    assert_eq!(env.keys(), AFTER);
}

#[test]
fn the_cli_cannot_keep() {
    let mut env = Env::new();
    env.start_trial();
    for caller in [Caller::cli_interactive(), Caller::cli_agent()] {
        let e = env.call(Request::TrialKeep, caller).unwrap_err();
        assert_eq!(e.code, ErrorCode::PermissionDenied);
    }
    assert!(env.status().is_some());
}

#[test]
fn expiry_reverts_and_records_a_trial_entry() {
    let mut env = Env::new();
    env.start_trial();
    env.app.expire_trial(later(30));
    assert_eq!(env.keys(), AFTER, "期限前は戻さない");

    env.app.expire_trial(later(61));
    assert_eq!(env.keys(), BEFORE);
    assert_eq!(env.status(), None);
    assert!(!env.record_file_exists());
    let h = env.history();
    assert_eq!(h.len(), 2);
    assert_eq!(h[1].source, HistorySource::Trial);
    let a = env.audit();
    let last = a.last().unwrap();
    assert_eq!(
        (last.command.as_str(), last.caller),
        ("trial.timeout", HistorySource::Trial)
    );
    assert!(matches!(
        env.trial_events().last(),
        Some(Event::TrialReverted(e)) if e.changed_count == 2 && e.skipped_count == 0
    ));
}

#[test]
fn keep_after_the_deadline_is_too_late() {
    let mut env = Env::new();
    env.start_trial();
    let e = env.app.trial_keep_at(Caller::gui(), later(61)).unwrap_err();
    assert_eq!(e.code, ErrorCode::NotFound);
}

#[test]
fn revert_now_and_undo_end_the_trial() {
    let mut env = Env::new();
    env.start_trial();
    env.call(Request::TrialRevert, Caller::gui()).unwrap();
    assert_eq!(env.keys(), BEFORE);
    assert_eq!(env.status(), None);

    // CLI の undo は、確認の表示（書かない）を通してから即座に戻す
    env.start_trial();
    env.call(Request::HistoryUndo, Caller::cli_interactive()).unwrap();
    assert_eq!(env.keys(), AFTER);
    let v = env
        .call(
            Request::HistoryUndoNow(CommandParams::default()),
            Caller::cli_agent(),
        )
        .unwrap();
    let r: HistoryWriteResult = serde_json::from_value(v).unwrap();
    assert_eq!(r.changes.len(), 2);
    assert_eq!(env.keys(), BEFORE);
    assert_eq!(env.status(), None);
    assert_eq!(env.audit().last().unwrap().command, "history.undo_now");

    env.start_trial();
    env.app.handle_tray(TrayCommand::Undo);
    assert_eq!(env.keys(), BEFORE);
}

#[test]
fn other_writes_are_refused_while_trying() {
    let mut env = Env::new();
    env.start_trial();
    for caller in [Caller::gui(), Caller::cli_interactive(), Caller::cli_agent()] {
        assert_trial_active(env.call(plain_req(), caller).unwrap_err());
        assert_trial_active(env.call(trial_req(60), caller).unwrap_err());
        assert_trial_active(
            env.call(
                Request::KeymapSetKey(SetKeyParams {
                    layer: 0,
                    row: 0,
                    col: 1,
                    keycode: 0x08,
                    expected: 0x05,
                }),
                caller,
            )
            .unwrap_err(),
        );
        assert_trial_active(
            env.call(Request::HistoryRedoNow(CommandParams::default()), caller)
                .unwrap_err(),
        );
    }
    for request in [
        Request::HistoryUndo,
        Request::HistoryRedo,
        Request::HistoryGoto(HistoryIdParams { id: 0 }),
    ] {
        assert_trial_active(env.call(request, Caller::gui()).unwrap_err());
    }
    assert!(env.app.handle(Request::KeymapGet).is_ok(), "読むのはよい");
    assert_eq!(env.st.lock().unwrap().keycode(1, 0, 1), 0x00);
}

#[test]
fn an_approval_granted_during_a_trial_writes_nothing() {
    let mut env = Env::new();
    let waiting = env.send(plain_req(), Caller::cli_agent());
    assert!(waiting.try_recv().is_err(), "承認待ち");
    env.start_trial();
    let v = env
        .call(
            Request::ApprovalApprove(ApprovalIdParams { id: "p1".into() }),
            Caller::gui(),
        )
        .unwrap();
    let r: ApprovalResolved = serde_json::from_value(v).unwrap();
    assert_eq!(r.outcome, ApprovalOutcome::Failed);
    assert!(r.message.unwrap().contains("戻してから"));
    assert_trial_active(response_of(&waiting).unwrap_err());
    assert_eq!(env.st.lock().unwrap().keycode(1, 0, 1), 0x00);
}

#[test]
fn an_agent_trial_starts_after_approval() {
    let mut env = Env::new();
    let request = Request::KeymapApply(ApplyParams {
        changes: vec![change(1, 0, 1, 0x08, 0x00)],
        trial_secs: Some(30),
        ..Default::default()
    });
    let waiting = env.send(request, Caller::cli_agent());
    assert_eq!(env.status(), None);
    assert!(!env.record_file_exists());
    env.call(
        Request::ApprovalApprove(ApprovalIdParams { id: "p1".into() }),
        Caller::gui(),
    )
    .unwrap();
    let r: ApplyResult = serde_json::from_value(response_of(&waiting).unwrap()).unwrap();
    assert_eq!(r.trial.unwrap().remaining_secs, 30);
    assert_eq!(env.history()[0].source, HistorySource::Agent);
}

#[test]
fn seconds_out_of_range_write_nothing() {
    let mut env = Env::new();
    for secs in [0, 4, 601] {
        let e = env.call(trial_req(secs), Caller::gui()).unwrap_err();
        assert_eq!(e.code, ErrorCode::InvalidParams);
    }
    assert_eq!(env.keys(), BEFORE);
}

#[test]
fn without_a_record_file_nothing_is_written() {
    let mut env = Env::new();
    // 記録の一時ファイルの場所をディレクトリにして、保存を失敗させる
    std::fs::create_dir_all(env.tmp.path().join("trial.tmp")).unwrap();
    let e = env.call(trial_req(60), Caller::gui()).unwrap_err();
    assert_eq!(e.code, ErrorCode::Internal);
    assert_eq!(env.keys(), BEFORE);
    assert_eq!(env.status(), None);
}

#[test]
fn keys_changed_outside_are_not_overwritten() {
    let mut env = Env::new();
    env.start_trial();
    env.st.lock().unwrap().set(0, 1, 0, 0x2C);
    env.app.expire_trial(later(61));
    assert_eq!(env.keys(), (0x04, 0x2C));
    assert!(matches!(
        env.trial_events().last(),
        Some(Event::TrialReverted(e)) if e.skipped_count == 1
    ));
    let h = env.history();
    assert_eq!(
        h.iter().map(|e| e.source).collect::<Vec<_>>(),
        [HistorySource::Gui, HistorySource::External, HistorySource::Trial]
    );
}

#[test]
fn a_write_that_fails_halfway_is_reverted() {
    let mut env = Env::new();
    env.st.lock().unwrap().ignore_writes_to = vec![(0, 1, 0)];
    let e = env.call(trial_req(60), Caller::gui()).unwrap_err();
    assert_eq!(e.code, ErrorCode::VerifyFailed);
    assert_eq!(env.keys(), BEFORE);
    assert_eq!(env.status(), None);
    assert!(!env.record_file_exists());
}

#[test]
fn unplugged_at_the_deadline_reverts_only_on_the_same_keyboard() {
    let mut env = Env::new();
    env.start_trial();
    env.unplug();
    env.app.expire_trial(later(61));
    assert_eq!(env.status().unwrap().remaining_secs, 0);
    assert!(env.record_file_exists());
    assert_eq!(env.app.tray_state().trial, Some(TrayTrial::Waiting));

    // 別の uid のキーボードには書かない。そちらへの普通の書き込みはできる
    let other = keyboard_state();
    {
        let mut st = other.lock().unwrap();
        st.uid = 0x99;
        st.set(0, 0, 0, 0x07);
    }
    env.plug(&other, "/dev/hidraw8");
    assert_eq!(other.lock().unwrap().keycode(0, 0, 0), 0x07);
    assert_eq!(other.lock().unwrap().set_keycode_count, 0);
    env.call(plain_req(), Caller::gui()).unwrap();
    assert_eq!(
        env.call(trial_req(60), Caller::gui()).unwrap_err().code,
        ErrorCode::Conflict,
        "記録が残っている間は次の試し打ちを始めない"
    );
    assert_eq!(
        env.call(Request::TrialRevert, Caller::gui()).unwrap_err().code,
        ErrorCode::NotConnected
    );

    let st = env.st.clone();
    env.plug(&st, "/dev/hidraw9");
    assert_eq!(env.keys(), BEFORE);
    assert_eq!(env.status(), None);
}

#[test]
fn a_restarted_daemon_reverts_the_left_over_trial() {
    let mut env = Env::new();
    env.start_trial();
    let broadcaster = Broadcaster::default();
    env.app = start(env.tmp.path(), &env.shared, &broadcaster);
    assert_eq!(env.keys(), BEFORE);
    assert!(!env.record_file_exists());
}

#[test]
fn entering_vial_mode_reverts_first() {
    let mut env = Env::new();
    env.start_trial();
    env.call(Request::VialModeSet(VialMode { active: true }), Caller::gui())
        .unwrap();
    assert_eq!(env.keys(), BEFORE);
    assert_eq!(env.status(), None);
    assert_eq!(env.app.status().status, KeyboardState::ClosedByVialMode);
}

#[test]
fn vial_mode_is_refused_when_the_trial_cannot_be_reverted() {
    let mut env = Env::new();
    env.start_trial();
    env.unplug();
    let enter = Request::VialModeSet(VialMode { active: true });
    let e = env.call(enter.clone(), Caller::gui()).unwrap_err();
    assert_eq!(e.code, ErrorCode::NotConnected);
    env.app.handle_tray(TrayCommand::SetVialMode(true));
    assert_ne!(env.app.status().status, KeyboardState::ClosedByVialMode);
    // 期限が過ぎて復帰待ちになれば、そのキーボードが無くても入れる
    env.app.expire_trial(later(61));
    env.call(enter, Caller::gui()).unwrap();
    assert!(env.status().is_some());
}
