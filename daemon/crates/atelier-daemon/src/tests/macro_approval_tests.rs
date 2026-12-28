//! CLI・エージェントからのマクロの承認（ipc.md §4.35〜§4.37）。コマンドは偽物（FakePlatform）に記録するだけで、
//! 実際には何も実行しない。

use std::sync::mpsc::Receiver;
use std::time::{Duration, Instant};

use super::*;
use crate::audit::AuditLog;
use crate::macros::MacroService;
use crate::macros::exec::{Pin, check_approved};
use crate::macros::store::Store;
use crate::macros::tests::TempDir;
use crate::notify::RecordingNotifier;
use crate::platform::fake::{Call, FakePlatform};
use atelier_ipc::server::{Connection, Incoming};
use serde_json::json;

const SECRET_COMMAND: &str = "echo SECRET-COMMAND";
const SECRET_TEXT: &str = "SECRET-TEXT";

struct Env {
    app: App,
    fake: FakePlatform,
    broadcaster: Broadcaster,
    events: Receiver<String>,
    notes: RecordingNotifier,
    tmp: TempDir,
}

fn callers() -> [Caller; 3] {
    let session = Caller {
        agent_session: true,
        ..Caller::cli_interactive()
    };
    [Caller::cli_interactive(), Caller::cli_agent(), session]
}

fn definition(id: &str) -> Value {
    json!({"id": id, "name": "秘密のマクロ", "actions": [
        {"type": "run_command", "command": SECRET_COMMAND},
        {"type": "paste_text", "text": SECRET_TEXT},
    ]})
}

fn outcome(rx: &Receiver<String>) -> Result<Value, ErrorBody> {
    // 実行は別スレッドなので少し待つ
    let line = rx.recv_timeout(Duration::from_secs(5)).expect("応答があるはず");
    Response::decode(&line).unwrap().outcome
}

impl Env {
    fn new() -> Self {
        let tmp = TempDir::new("macro-approval");
        let fake = FakePlatform::default();
        let broadcaster = Broadcaster::default();
        let events = broadcaster.subscribe();
        let notes = RecordingNotifier::default();
        let app = App::new(Box::new(Shared::default()), broadcaster.clone())
            .with_macros(MacroService::new(
                tmp.path().to_path_buf(),
                Box::new(fake.clone()),
                broadcaster.clone(),
            ))
            .with_audit(AuditLog::new(tmp.path().to_path_buf()))
            .with_notifier(Box::new(notes.clone()));
        Self {
            app,
            fake,
            broadcaster,
            events,
            notes,
            tmp,
        }
    }

    fn send_on(&mut self, conn: Connection, method: &str, params: Value, caller: Caller) {
        self.app.dispatch(Incoming {
            conn,
            id: 7,
            request: Request::from_parts(method, params).unwrap(),
            caller,
        });
    }

    fn send(&mut self, method: &str, params: Value, caller: Caller) -> Receiver<String> {
        let (conn, rx) = Connection::pair();
        self.send_on(conn, method, params, caller);
        rx
    }

    fn call(&mut self, method: &str, params: Value, caller: Caller) -> Result<Value, ErrorBody> {
        let rx = self.send(method, params, caller);
        outcome(&rx)
    }

    fn gui(&mut self, method: &str, params: Value) -> Result<Value, ErrorBody> {
        self.call(method, params, Caller::gui())
    }

    fn plan(&mut self, params: Value, caller: Caller) -> String {
        let r = self.call("macro.plan", params, caller).unwrap();
        r["plan_id"].as_str().unwrap().to_owned()
    }

    /// GUI で保存して承認済みにする。
    fn save(&mut self, def: Value) -> String {
        let plan = self.plan(json!({"op": "create", "macro": def}), Caller::gui());
        let r = self.gui("macro.apply", json!({"plan_id": plan})).unwrap();
        r["revision"].as_str().unwrap().to_owned()
    }

    /// GUI で上書き保存する（承認し直し）。
    fn resave(&mut self, def: Value) {
        let id = def["id"].clone();
        let got = self.gui("macro.get", json!({"id": id})).unwrap();
        let plan = self.plan(
            json!({"op": "update", "macro": def, "base_revision": got["revision"]}),
            Caller::gui(),
        );
        self.gui("macro.apply", json!({"plan_id": plan})).unwrap();
    }

    fn request_create(&mut self, def: Value, caller: Caller) -> Receiver<String> {
        let plan = self.plan(json!({"op": "create", "macro": def}), caller);
        self.send("macro.request_apply", json!({"plan_id": plan}), caller)
    }

    fn pending(&mut self) -> Vec<PendingDto> {
        let v = self.app.handle(Request::ApprovalList).unwrap();
        serde_json::from_value::<ApprovalListResult>(v).unwrap().pending
    }

    fn only_pending(&mut self) -> PendingDto {
        let mut p = self.pending();
        assert_eq!(p.len(), 1);
        p.remove(0)
    }

    fn approve(&mut self) -> ApprovalResolved {
        let p = self.only_pending();
        let digest = p.macro_review.unwrap().digest;
        let v = self
            .gui("approval.approve_macro", json!({"id": p.id, "digest": digest}))
            .unwrap();
        serde_json::from_value(v).unwrap()
    }

    fn macro_file(&self, id: &str) -> Option<String> {
        std::fs::read_to_string(self.tmp.path().join("macros").join(format!("{id}.atmacro"))).ok()
    }

    fn runs(&self) -> usize {
        self.fake
            .state()
            .calls
            .iter()
            .filter(|c| matches!(c, Call::Run { .. }))
            .count()
    }

    fn audit(&self) -> Vec<AuditEntry> {
        AuditLog::new(self.tmp.path().to_path_buf()).list(None, None)
    }

    fn put_action(&self, script: &str) {
        let dir = self.tmp.path().join("actions").join("act");
        std::fs::create_dir_all(&dir).unwrap();
        let atact = json!({"format": 1, "name": "a", "params": [], "run": {"linux": "run.sh"}});
        std::fs::write(dir.join("action.atact"), atact.to_string()).unwrap();
        std::fs::write(dir.join("run.sh"), script).unwrap();
    }

    fn approve_action(&mut self) {
        let r = self
            .gui("action.plan", json!({"op": "approve", "id": "act"}))
            .unwrap();
        self.gui("action.apply", json!({"plan_id": r["plan_id"]}))
            .unwrap();
    }

    /// 呼び先のマクロとアクションを持つ、承認済みのマクロ `main`。
    fn save_graph(&mut self) {
        self.put_action("echo 1");
        self.approve_action();
        self.save(definition("child"));
        self.save(json!({"id": "main", "name": "main", "actions": [
            {"type": "call_macro", "macro": "child"},
            {"type": "custom", "action": "act"},
        ]}));
    }
}

#[test]
fn cli_has_no_way_to_write_without_approval() {
    let mut env = Env::new();
    for caller in callers() {
        let plan = env.plan(json!({"op": "create", "macro": definition("m")}), caller);
        // GUI 向けの書き込み口は使えない（plan_id を持っていても）
        let e = env
            .call("macro.apply", json!({"plan_id": plan}), caller)
            .unwrap_err();
        assert_eq!(e.code, ErrorCode::PermissionDenied);
        // `handle_as` を直接通しても同じ
        let req = Request::from_parts("macro.apply", json!({"plan_id": plan})).unwrap();
        assert_eq!(
            env.app.handle_as(req, caller).unwrap_err().code,
            ErrorCode::PermissionDenied
        );
        for (method, params) in [
            ("action.plan", json!({"op": "approve", "id": "act"})),
            ("action.apply", json!({"plan_id": "x"})),
            ("action.create", json!({"id": "a", "name": "a"})),
            ("bundle.import", json!({"pack": {"format": 1}, "resolutions": []})),
        ] {
            assert_eq!(
                env.call(method, params, caller).unwrap_err().code,
                ErrorCode::PermissionDenied,
                "{method}"
            );
        }
    }
    assert_eq!(env.macro_file("m"), None);
}

#[test]
fn save_and_delete_wait_for_the_gui_for_every_cli_caller() {
    for caller in callers() {
        let mut env = Env::new();
        let rx = env.request_create(definition("m"), caller);
        assert!(rx.try_recv().is_err(), "応答は保留");
        assert_eq!(env.macro_file("m"), None);
        let p = env.only_pending();
        assert_eq!(p.method, "macro.request_apply");
        assert_eq!(p.command, "macro apply m");
        let review = p.macro_review.unwrap();
        assert_eq!(review.kind, MacroReviewKind::Save);
        assert!(review.after.as_deref().unwrap().contains(SECRET_COMMAND));
        let shown = review.after.clone().unwrap();

        assert_eq!(env.approve().outcome, ApprovalOutcome::Approved);
        assert_eq!(outcome(&rx).unwrap()["op"], "create");
        assert_eq!(env.macro_file("m").unwrap(), shown, "表示した全文が書かれる");

        let revision = env.gui("macro.get", json!({"id": "m"})).unwrap()["revision"].clone();
        let plan = env.plan(
            json!({"op": "delete", "id": "m", "base_revision": revision}),
            caller,
        );
        let rx = env.send("macro.request_apply", json!({"plan_id": plan}), caller);
        assert!(rx.try_recv().is_err());
        assert!(env.macro_file("m").is_some());
        let review = env.only_pending().macro_review.unwrap();
        assert_eq!(review.kind, MacroReviewKind::Delete);
        assert!(review.before.as_deref().unwrap().contains(SECRET_TEXT));
        env.approve();
        assert_eq!(outcome(&rx).unwrap()["op"], "delete");
        assert_eq!(env.macro_file("m"), None);
    }
}

#[test]
fn test_runs_directly_only_for_gui_and_interactive_cli() {
    let mut env = Env::new();
    env.save(definition("m"));
    let [interactive, agent, session] = callers();
    env.call("macro.test", json!({"id": "m"}), Caller::gui()).unwrap();
    env.call("macro.test", json!({"id": "m"}), interactive).unwrap();
    assert_eq!(env.runs(), 2);
    assert!(env.pending().is_empty());
    for caller in [agent, session] {
        let e = env.call("macro.test", json!({"id": "m"}), caller).unwrap_err();
        assert_eq!(e.code, ErrorCode::PermissionDenied);
        // 毎回承認が要る
        for _ in 0..2 {
            let before = env.runs();
            let rx = env.send("macro.request_test", json!({"id": "m"}), caller);
            assert!(rx.try_recv().is_err());
            assert_eq!(env.runs(), before);
            let review = env.only_pending().macro_review.unwrap();
            assert_eq!(review.kind, MacroReviewKind::Test);
            assert_eq!(env.approve().outcome, ApprovalOutcome::Approved);
            assert_eq!(outcome(&rx).unwrap()["id"], "m");
            assert_eq!(env.runs(), before + 1);
        }
    }
}

#[test]
fn unapproved_or_modified_macros_are_not_run_or_queued() {
    let mut env = Env::new();
    env.save(definition("m"));
    let path = env.tmp.path().join("macros/m.atmacro");
    let text = std::fs::read_to_string(&path)
        .unwrap()
        .replace("SECRET-TEXT", "changed");
    std::fs::write(&path, text).unwrap();
    std::fs::write(
        env.tmp.path().join("macros/n.atmacro"),
        json!({"format": 1, "id": "n", "name": "n", "actions": [{"type": "delay", "ms": 1}]}).to_string(),
    )
    .unwrap();
    for (id, code) in [("m", ErrorCode::HashMismatch), ("n", ErrorCode::ApprovalRequired)] {
        for (method, caller) in [
            ("macro.test", Caller::gui()),
            ("macro.test", Caller::cli_interactive()),
            ("macro.request_test", Caller::cli_agent()),
        ] {
            let e = env.call(method, json!({"id": id}), caller).unwrap_err();
            assert_eq!(e.code, code, "{method} {id}");
        }
    }
    assert_eq!(env.runs(), 0);
    assert!(env.pending().is_empty());
}

#[test]
fn only_the_gui_approves_and_only_with_what_it_showed() {
    let mut env = Env::new();
    let _rx = env.request_create(definition("m"), Caller::cli_agent());
    let p = env.only_pending();
    let digest = p.macro_review.unwrap().digest;
    for caller in callers() {
        let e = env
            .call(
                "approval.approve_macro",
                json!({"id": p.id, "digest": digest}),
                caller,
            )
            .unwrap_err();
        assert_eq!(e.code, ErrorCode::PermissionDenied);
    }
    // 中身を表示できない古い GUI の承認は通さない
    let e = env.gui("approval.approve", json!({"id": p.id})).unwrap_err();
    assert_eq!(e.code, ErrorCode::InvalidParams);
    let e = env
        .gui("approval.approve_macro", json!({"id": p.id, "digest": "0"}))
        .unwrap_err();
    assert_eq!(e.code, ErrorCode::Conflict);
    assert_eq!(env.pending().len(), 1);
    assert_eq!(env.macro_file("m"), None);
}

#[test]
fn a_plan_queued_for_approval_cannot_be_applied_again() {
    let mut env = Env::new();
    let caller = Caller::cli_agent();
    let plan = env.plan(json!({"op": "create", "macro": definition("m")}), caller);
    let _rx = env.send("macro.request_apply", json!({"plan_id": plan}), caller);
    let e = env.gui("macro.apply", json!({"plan_id": plan})).unwrap_err();
    assert_eq!(e.code, ErrorCode::PlanExpired);
}

/// 承認待ちの間に `change` すると、承認しても `conflict` で何もしない。
fn conflicts_after(test: bool, change: impl FnOnce(&mut Env)) {
    let mut env = Env::new();
    env.save_graph();
    let caller = Caller::cli_agent();
    let rx = if test {
        env.send("macro.request_test", json!({"id": "main"}), caller)
    } else {
        let rev = env.gui("macro.get", json!({"id": "main"})).unwrap()["revision"].clone();
        let mut def = env.gui("macro.get", json!({"id": "main"})).unwrap()["macro"].clone();
        def["name"] = json!("新しい名前");
        let plan = env.plan(
            json!({"op": "update", "macro": def, "base_revision": rev}),
            caller,
        );
        env.send("macro.request_apply", json!({"plan_id": plan}), caller)
    };
    assert!(rx.try_recv().is_err());
    change(&mut env);
    let before = env.macro_file("main");
    assert_eq!(env.approve().outcome, ApprovalOutcome::Failed);
    assert_eq!(outcome(&rx).unwrap_err().code, ErrorCode::Conflict);
    assert_eq!(env.macro_file("main"), before);
    assert_eq!(env.runs(), 0);
}

#[test]
fn changes_while_waiting_are_a_conflict() {
    for test in [false, true] {
        // 対象（承認し直されていても）
        conflicts_after(test, |env| {
            env.resave(json!({"id": "main", "name": "main", "actions": [{"type": "delay", "ms": 1}]}));
        });
        // 呼び先のマクロ
        conflicts_after(test, |env| {
            env.resave(json!({"id": "child", "name": "c", "actions": [{"type": "delay", "ms": 1}]}));
        });
        // ユーザー定義アクション（書き換えただけ／承認し直し）
        conflicts_after(test, |env| env.put_action("echo 2"));
        conflicts_after(test, |env| {
            env.put_action("echo 2");
            env.approve_action();
        });
    }
}

#[test]
fn an_approved_test_runs_the_called_macros_and_actions() {
    let mut env = Env::new();
    env.save_graph();
    let rx = env.send("macro.request_test", json!({"id": "main"}), Caller::cli_agent());
    assert_eq!(env.approve().outcome, ApprovalOutcome::Approved);
    outcome(&rx).unwrap();
    // 呼び先のコマンドと、ユーザー定義アクション
    assert_eq!(env.runs(), 2);
}

#[test]
fn execution_is_pinned_to_the_approved_content() {
    let mut env = Env::new();
    env.save_graph();
    let store = Store::new(env.tmp.path().to_path_buf());
    let revision = |env: &mut Env, id: &str| {
        env.gui("macro.get", json!({"id": id})).unwrap()["revision"]
            .as_str()
            .unwrap()
            .to_owned()
    };
    let mut pin = Pin::default();
    for id in ["main", "child"] {
        let r = revision(&mut env, id);
        pin.macros.insert(id.into(), r);
    }
    let hash = env.gui("action.get", json!({"id": "act"})).unwrap()["action"]["hash"].clone();
    pin.actions.insert("act".into(), hash.as_str().unwrap().into());
    assert!(check_approved(&store, &env.broadcaster, "main", Some(&pin)).is_ok());

    // 実行を待つ間に書き換えて承認し直されても、承認した内容と違えば動かさない
    env.put_action("echo 2");
    env.approve_action();
    let e = check_approved(&store, &env.broadcaster, "main", Some(&pin)).unwrap_err();
    assert_eq!(e.code, ErrorCode::Conflict);
    env.put_action("echo 1");
    env.approve_action();
    env.resave(json!({"id": "child", "name": "c", "actions": [{"type": "delay", "ms": 1}]}));
    let e = check_approved(&store, &env.broadcaster, "main", Some(&pin)).unwrap_err();
    assert_eq!(e.code, ErrorCode::Conflict);
}

#[test]
fn reject_expire_and_disconnect_do_nothing() {
    let mut env = Env::new();
    env.save(definition("kept"));
    let caller = Caller::cli_agent();

    // 却下
    let rx = env.request_create(definition("a"), caller);
    let id = env.only_pending().id;
    env.gui("approval.reject", json!({"id": id})).unwrap();
    assert_eq!(outcome(&rx).unwrap_err().code, ErrorCode::ApprovalRejected);

    // 期限切れ
    let rx = env.send("macro.request_test", json!({"id": "kept"}), caller);
    env.app
        .expire_approvals(Instant::now() + Duration::from_secs(121));
    assert_eq!(outcome(&rx).unwrap_err().code, ErrorCode::ApprovalTimeout);

    // 呼び出し元の切断（片付けの前に承認が届いても何もしない）
    let plan = env.plan(json!({"op": "create", "macro": definition("b")}), caller);
    let (conn, _rx) = Connection::pair();
    env.send_on(
        conn.clone(),
        "macro.request_apply",
        json!({"plan_id": plan}),
        caller,
    );
    conn.close();
    assert_eq!(env.approve().outcome, ApprovalOutcome::Failed);
    let (conn, _rx) = Connection::pair();
    env.send_on(conn.clone(), "macro.request_test", json!({"id": "kept"}), caller);
    conn.close();
    env.app.drop_dead_approvals();

    assert!(env.pending().is_empty());
    assert_eq!(env.macro_file("a"), None);
    assert_eq!(env.macro_file("b"), None);
    assert_eq!(env.runs(), 0);
    let results: Vec<_> = env.audit().iter().map(|e| e.result).collect();
    assert!(results.contains(&AuditResult::Rejected) && results.contains(&AuditResult::Expired));
}

#[test]
fn audit_log_and_notifications_have_no_contents() {
    let mut env = Env::new();
    let caller = Caller::cli_agent();
    let rx = env.request_create(definition("m"), caller);
    env.approve();
    outcome(&rx).unwrap();
    let rx = env.send("macro.request_test", json!({"id": "m"}), caller);
    env.approve();
    outcome(&rx).unwrap();
    env.call("macro.test", json!({"id": "m"}), Caller::cli_interactive())
        .unwrap();
    let rx = env.send("macro.request_test", json!({"id": "m"}), caller);
    let id = env.only_pending().id;
    env.gui("approval.reject", json!({"id": id})).unwrap();
    outcome(&rx).unwrap_err();

    let log = std::fs::read_to_string(env.tmp.path().join("audit.jsonl")).unwrap();
    let notes = format!("{:?}", env.notes.0.lock().unwrap());
    for text in [&log, &notes] {
        assert!(!text.contains("SECRET"), "{text}");
    }
    assert!(notes.contains("秘密のマクロ"));
    let entries = env.audit();
    let commands: Vec<_> = entries.iter().map(|e| e.command.as_str()).collect();
    assert!(commands.contains(&"macro apply m") && commands.contains(&"macro test m"));
    let agent_test = entries
        .iter()
        .find(|e| e.command == "macro test m" && e.approval == AuditApproval::Approved)
        .unwrap();
    assert_eq!(agent_test.result, AuditResult::Ok);
    // 流れるイベントのうち、中身を持つのは承認待ちの画面用だけ
    for line in env.events.try_iter() {
        if !line.contains("approval.created") {
            assert!(!line.contains("SECRET"), "{line}");
        }
    }
}

// ---------------------------------------------------------------------------
// no_wait（ipc.md §4.41・§4.42）
// ---------------------------------------------------------------------------

impl Env {
    fn queue(&mut self, method: &str, params: Value) -> (String, Receiver<String>, Connection) {
        let (conn, rx) = Connection::pair();
        self.send_on(conn.clone(), method, params, Caller::cli_agent());
        let id = outcome(&rx).unwrap()["queued"]["approval_id"]
            .as_str()
            .unwrap()
            .to_owned();
        (id, rx, conn)
    }

    fn approve_queued(&mut self, id: &str) {
        let digest = self
            .pending()
            .into_iter()
            .find(|p| p.id == id)
            .and_then(|p| p.macro_review)
            .unwrap()
            .digest;
        self.gui("approval.approve_macro", json!({"id": id, "digest": digest}))
            .unwrap();
    }

    fn state_of(&mut self, id: &str) -> Value {
        self.call("approval.status", json!({"id": id}), Caller::cli_agent())
            .unwrap()
    }
}

#[test]
fn no_wait_macro_save_and_test_run_after_the_caller_is_gone() {
    let mut env = Env::new();
    let plan = env.plan(
        json!({"op": "create", "macro": definition("m")}),
        Caller::cli_agent(),
    );
    let (id, rx, conn) = env.queue("macro.request_apply", json!({"plan_id": plan, "no_wait": true}));
    conn.close();
    env.app.drop_dead_approvals();
    env.approve_queued(&id);
    assert_eq!(env.state_of(&id), json!({"id": id, "state": "approved"}));
    assert!(rx.try_recv().is_err(), "二重に応答しない");
    env.gui("macro.get", json!({"id": "m"})).unwrap();

    let (id, rx, conn) = env.queue("macro.request_test", json!({"id": "m", "no_wait": true}));
    conn.close();
    env.app.drop_dead_approvals();
    env.approve_queued(&id);
    let started = Instant::now();
    while env.fake.state().calls.is_empty() {
        assert!(started.elapsed() < Duration::from_secs(5), "実行されるはず");
        std::thread::sleep(Duration::from_millis(10));
    }
    assert_eq!(env.state_of(&id)["state"], "approved");
    assert!(rx.try_recv().is_err());
    let status = env.state_of(&id).to_string();
    assert!(!status.contains("SECRET"), "{status}");
}
