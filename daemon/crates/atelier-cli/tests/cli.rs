//! CLI の通し試験。本物のデーモンの代わりに、`atelier-ipc` のサーバーを使った**台本どおりに答える偽デーモン**を立てる
//! （HID にも、ユーザーのデスクトップにも触らない）。

use std::ffi::OsString;
use std::io::Cursor;
use std::net::TcpListener;
use std::path::PathBuf;
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::mpsc;
use std::sync::{Arc, Mutex};

use atelier_cli::{Env, run};
use atelier_ipc::auth::{ConnectionFile, write_connection_file};
use atelier_ipc::message::*;
use atelier_ipc::server::{Broadcaster, ServerConfig, spawn};
use serde_json::{Value, json};

const TOKEN: &str = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff";

/// 偽デーモンが受けた要求と、その呼び出し元。
type Seen = Arc<Mutex<Vec<(Request, Caller)>>>;
type Handler = Box<dyn Fn(&Request, &Broadcaster) -> Result<Value, ErrorBody> + Send>;

struct Mock {
    dir: PathBuf,
    seen: Seen,
}

fn unique_dir() -> PathBuf {
    static N: AtomicU32 = AtomicU32::new(0);
    let d = std::env::temp_dir().join(format!(
        "atelier-cli-test-{}-{}",
        std::process::id(),
        N.fetch_add(1, Ordering::Relaxed)
    ));
    let _ = std::fs::remove_dir_all(&d);
    d
}

fn start(handler: Handler) -> Mock {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    let (tx, rx) = mpsc::channel::<atelier_ipc::server::Incoming>();
    let b = spawn(
        listener,
        ServerConfig {
            token: TOKEN.into(),
            protocol_version: 1,
            daemon_version: "0.1.0".into(),
        },
        tx,
    );
    let dir = unique_dir();
    write_connection_file(
        &dir,
        &ConnectionFile {
            protocol_version: 1,
            port,
            token: TOKEN.into(),
            pid: 1,
        },
    )
    .unwrap();
    let seen: Seen = Arc::default();
    let seen2 = seen.clone();
    std::thread::spawn(move || {
        for inc in rx {
            seen2.lock().unwrap().push((inc.request.clone(), inc.caller));
            let outcome = handler(&inc.request, &b);
            inc.conn.respond(Response { id: inc.id, outcome });
        }
    });
    Mock { dir, seen }
}

struct Out {
    code: i32,
    out: String,
    err: String,
}

fn atelier(mock: &Mock, args: &[&str], tty: bool, agent_env: Option<&str>, stdin: &str) -> Out {
    let mut out = Vec::new();
    let mut err = Vec::new();
    let mut input = Cursor::new(stdin.as_bytes().to_vec());
    let argv: Vec<OsString> = std::iter::once("atelier")
        .chain(args.iter().copied())
        .map(OsString::from)
        .collect();
    let code = run(
        argv,
        Env {
            stdin_is_tty: tty,
            agent_session: agent_env.map(str::to_owned),
            output: None,
            config_dir: Some(mock.dir.clone().into_os_string()),
        },
        &mut out,
        &mut err,
        &mut input,
    );
    Out {
        code,
        out: String::from_utf8(out).unwrap(),
        err: String::from_utf8(err).unwrap(),
    }
}

/// 1 行 3 列・2 レイヤーのキーマップ。layer0 = A B C。
fn keymap() -> KeymapResult {
    let key = |col: u8| KeyDto {
        row: 0,
        col,
        x: f64::from(col),
        y: 0.0,
        w: 1.0,
        h: 1.0,
        r: 0.0,
        rx: 0.0,
        ry: 0.0,
        layout_index: None,
        layout_option: None,
    };
    KeymapResult {
        layers: 2,
        rows: 1,
        cols: 3,
        keycode_version: 6,
        layout: LayoutDto {
            keys: vec![key(0), key(1), key(2)],
            labels: vec![],
            choices: vec![],
        },
        keymap: vec![vec![vec![4, 5, 6]], vec![vec![1, 1, 1]]],
        revision: Some("aaaabbbbccccdddd".into()),
    }
}

fn ok<T: serde::Serialize>(v: &T) -> Result<Value, ErrorBody> {
    Ok(serde_json::to_value(v).unwrap())
}

fn applied(changes: &[(u8, u8, u8, u16, u16)], written: bool) -> ApplyResult {
    ApplyResult {
        changes: changes
            .iter()
            .map(|&(layer, row, col, before, after)| SetKeyResult {
                layer,
                row,
                col,
                before,
                after,
                written,
            })
            .collect(),
        dry_run: None,
        guard: None,
        approval_id: None,
        history_id: None,
        trial: None,
    }
}

fn write_yaml(mock: &Mock, name: &str, text: &str) -> String {
    std::fs::create_dir_all(&mock.dir).unwrap();
    let p = mock.dir.join(name);
    std::fs::write(&p, text).unwrap();
    p.display().to_string()
}

const EDIT: &str = "revision: aaaabbbbccccdddd\nlayers:\n  - index: 0\n    keys:\n      R0C0: KC_B\n";

fn plain_handler() -> Handler {
    Box::new(|req, _| match req {
        Request::KeymapGet => ok(&keymap()),
        Request::KeymapApply(p) => {
            let mut r = applied(&[(0, 0, 0, 4, 5)], p.dry_run != Some(true));
            if p.dry_run == Some(true) {
                r.dry_run = Some(true);
            }
            ok(&r)
        }
        _ => Err(ErrorBody::new(ErrorCode::Internal, "想定外の要求")),
    })
}

#[test]
fn no_daemon_is_exit_3_with_a_hint() {
    let mock = Mock {
        dir: unique_dir(),
        seen: Arc::default(),
    };
    let o = atelier(&mock, &["status"], true, None, "");
    assert_eq!(o.code, 3);
    assert!(
        o.err.contains("DAEMON_UNREACHABLE") && o.err.contains("ヒント"),
        "{}",
        o.err
    );
    let o = atelier(&mock, &["status", "--json"], true, None, "");
    let v: Value = serde_json::from_str(o.out.trim()).unwrap();
    assert_eq!(
        (v["ok"].clone(), v["schema_version"].clone()),
        (json!(false), json!(1))
    );
    assert_eq!(v["error"]["code"], "DAEMON_UNREACHABLE");
    assert!(v["error"]["hint"].as_str().unwrap().len() > 3);
}

#[test]
fn caller_is_declared_from_tty_and_agent_session_env() {
    let mock = start(plain_handler());
    let o = atelier(&mock, &["keymap", "export"], false, None, "");
    assert_eq!(o.code, 0, "{}", o.err);
    atelier(&mock, &["keymap", "export"], true, None, "");
    atelier(&mock, &["keymap", "export"], true, Some("1"), "");
    let seen = mock.seen.lock().unwrap();
    let agentic: Vec<bool> = seen.iter().map(|(_, c)| c.is_agentic()).collect();
    assert_eq!(
        agentic,
        vec![true, false, true],
        "TTY なし・TTY あり・TTY あり+環境変数"
    );
    assert!(seen.iter().all(|(_, c)| c.kind == ClientKind::Cli));
}

#[test]
fn export_writes_yaml_with_revision_and_diff_of_the_same_file_is_empty() {
    let mock = start(plain_handler());
    let path = mock.dir.join("km.yaml");
    std::fs::create_dir_all(&mock.dir).unwrap();
    let o = atelier(
        &mock,
        &["keymap", "export", "-o", path.to_str().unwrap()],
        false,
        None,
        "",
    );
    assert_eq!(o.code, 0, "{}", o.err);
    let text = std::fs::read_to_string(&path).unwrap();
    assert!(
        text.contains("revision: aaaabbbbccccdddd") && text.contains("R0C2: KC_C"),
        "{text}"
    );
    let o = atelier(
        &mock,
        &["keymap", "diff", path.to_str().unwrap(), "--json"],
        false,
        None,
        "",
    );
    assert_eq!(o.code, 0, "{}", o.err);
    let v: Value = serde_json::from_str(o.out.trim()).unwrap();
    assert_eq!(v["changed_count"], 0);
}

#[test]
fn diff_shows_changes_and_a_blocked_plan_is_exit_8_with_findings() {
    let finding = FindingDto {
        guard: "G3".into(),
        code: "escape_keys_missing".into(),
        message: "レイヤー0 から KC_A が無くなります".into(),
        blocking: true,
    };
    let f2 = finding.clone();
    let mock = start(Box::new(move |req, _| match req {
        Request::KeymapGet => ok(&keymap()),
        Request::KeymapApply(p) => {
            assert_eq!(p.dry_run, Some(true), "diff は dry_run");
            assert_eq!(p.base_revision.as_deref(), Some("aaaabbbbccccdddd"));
            let mut r = applied(&[(0, 0, 0, 4, 5)], false);
            r.dry_run = Some(true);
            r.guard = Some(GuardReport {
                findings: vec![f2.clone()],
                blocked: true,
                approval_required: true,
                changed_count: 1,
                max_changes: 24,
            });
            ok(&r)
        }
        _ => unreachable!(),
    }));
    let f = write_yaml(&mock, "km.yaml", EDIT);
    let o = atelier(&mock, &["keymap", "diff", &f, "--json"], false, None, "");
    assert_eq!(o.code, 8);
    let v: Value = serde_json::from_str(o.out.trim()).unwrap();
    assert_eq!(v["error"]["code"], "GUARDRAIL_BLOCKED");
    assert_eq!(
        v["error"]["details"]["findings"][0]["code"],
        "escape_keys_missing"
    );
    assert_eq!(v["error"]["details"]["changes"][0]["position"], "R0C0");
    let o = atelier(&mock, &["keymap", "diff", &f], false, None, "");
    assert_eq!(o.code, 8);
    assert!(o.err.contains("G3") && o.err.contains("拒否"), "{}", o.err);
}

#[test]
fn agentic_apply_waits_for_approval_ignores_yes_and_sends_wait_secs() {
    let mock = start(Box::new(|req, b| match req {
        Request::KeymapGet => ok(&keymap()),
        Request::KeymapApply(p) => {
            assert_eq!(p.wait_secs, Some(30));
            assert_eq!(p.base_revision.as_deref(), Some("aaaabbbbccccdddd"));
            assert_eq!(
                p.dry_run, None,
                "非対話はいきなり本番の apply（承認はデーモンが待たせる）"
            );
            // 承認待ちが出来たイベント
            b.send(&Event::ApprovalCreated(PendingDto {
                id: "p1".into(),
                at: "2026-12-19T12:00:00Z".into(),
                expires_at: "2026-12-19T12:00:30Z".into(),
                expires_in_secs: 30,
                source: HistorySource::Agent,
                method: "keymap.apply".into(),
                command: "x".into(),
                summary: "AI がキーマップを 1 キー変更しようとしています".into(),
                keyboard_uid: "u".into(),
                changed_count: 1,
                changes: vec![],
                findings: vec![],
                macro_review: None,
            }));
            let mut r = applied(&[(0, 0, 0, 4, 5)], true);
            r.approval_id = Some("p1".into());
            r.history_id = Some(2);
            ok(&r)
        }
        _ => unreachable!(),
    }));
    let f = write_yaml(&mock, "km.yaml", EDIT);
    let o = atelier(
        &mock,
        &["keymap", "apply", &f, "--yes", "--timeout", "30", "--json"],
        false,
        None,
        "",
    );
    assert_eq!(o.code, 0, "{}", o.err);
    assert!(o.err.contains("--yes は無視"), "{}", o.err);
    assert!(o.err.contains("承認を待っています"));
    let v: Value = serde_json::from_str(o.out.trim()).unwrap();
    assert_eq!(
        (
            v["written"].clone(),
            v["approval_id"].clone(),
            v["history_id"].clone()
        ),
        (json!(1), json!("p1"), json!(2))
    );
}

#[test]
fn agentic_apply_without_revision_is_refused_before_talking_to_the_keyboard() {
    let mock = start(plain_handler());
    let f = write_yaml(
        &mock,
        "km.yaml",
        "layers:\n  - index: 0\n    keys:\n      R0C0: KC_B\n",
    );
    let o = atelier(&mock, &["keymap", "apply", &f], false, None, "");
    assert_eq!(o.code, 2);
    assert!(o.err.contains("revision"));
    assert!(
        !mock
            .seen
            .lock()
            .unwrap()
            .iter()
            .any(|(r, _)| matches!(r, Request::KeymapApply(_)))
    );
}

#[test]
fn daemon_errors_map_to_exit_codes() {
    for (code, exit) in [
        (ErrorCode::ApprovalRejected, 6),
        (ErrorCode::ApprovalTimeout, 7),
        (ErrorCode::GuardrailBlocked, 8),
        (ErrorCode::Conflict, 9),
        (ErrorCode::NotConnected, 4),
        (ErrorCode::VialModeActive, 5),
    ] {
        let mock = start(Box::new(move |req, _| match req {
            Request::KeymapGet => ok(&keymap()),
            Request::KeymapApply(_) => Err(ErrorBody::new(code, "m")),
            _ => unreachable!(),
        }));
        let f = write_yaml(&mock, "km.yaml", EDIT);
        let o = atelier(&mock, &["keymap", "apply", &f], false, None, "");
        assert_eq!(o.code, exit, "{code:?}: {}", o.err);
        assert!(o.err.contains("ヒント"), "{code:?}");
    }
}

#[test]
fn interactive_apply_asks_yes_no_and_writes_only_after_yes() {
    let mock = start(plain_handler());
    let f = write_yaml(&mock, "km.yaml", EDIT);
    // n → 書かない
    let o = atelier(&mock, &["keymap", "apply", &f], true, None, "n\n");
    assert_eq!(o.code, 1);
    assert!(o.err.contains("[y/N]") && o.err.contains("中止"), "{}", o.err);
    let writes = |m: &Mock| {
        m.seen
            .lock()
            .unwrap()
            .iter()
            .filter(|(r, _)| matches!(r, Request::KeymapApply(p) if p.dry_run != Some(true)))
            .count()
    };
    assert_eq!(writes(&mock), 0);
    // y → 書く（承認待ちの wait_secs は付けない）
    let o = atelier(&mock, &["keymap", "apply", &f], true, None, "y\n");
    assert_eq!(o.code, 0, "{}", o.err);
    assert_eq!(writes(&mock), 1);
    let seen = mock.seen.lock().unwrap();
    let real = seen
        .iter()
        .find_map(|(r, _)| match r {
            Request::KeymapApply(p) if p.dry_run != Some(true) => Some(p.clone()),
            _ => None,
        })
        .unwrap();
    assert_eq!(real.wait_secs, None);
    drop(seen);
    // --yes は聞かない
    let o = atelier(&mock, &["keymap", "apply", &f, "--yes"], true, None, "");
    assert_eq!(o.code, 0, "{}", o.err);
    assert!(!o.err.contains("[y/N]"));
}

#[test]
fn set_builds_a_single_change_with_the_current_value_as_expected() {
    let mock = start(plain_handler());
    let o = atelier(
        &mock,
        &["keymap", "set", "0", "0,1", "KC_X", "--yes"],
        true,
        None,
        "",
    );
    assert_eq!(o.code, 0, "{}", o.err);
    let seen = mock.seen.lock().unwrap();
    let p = seen
        .iter()
        .find_map(|(r, _)| match r {
            Request::KeymapApply(p) => Some(p.clone()),
            _ => None,
        })
        .unwrap();
    assert_eq!(
        p.changes,
        vec![ApplyChange {
            layer: 0,
            row: 0,
            col: 1,
            keycode: 0x1B,
            expected: 5
        }]
    );
    drop(seen);
    let o = atelier(
        &mock,
        &["keymap", "set", "0", "9,9", "KC_X", "--yes"],
        true,
        None,
        "",
    );
    assert_eq!(o.code, 2);
    let o = atelier(
        &mock,
        &["keymap", "set", "0", "0,1", "KC_NOPE", "--yes"],
        true,
        None,
        "",
    );
    assert_eq!(o.code, 2);
}

#[test]
fn undo_is_immediate_for_agents_and_redo_sends_wait_secs() {
    let mock = start(Box::new(|req, _| match req {
        Request::HistoryUndoNow(_) | Request::HistoryRedoNow(_) => ok(&HistoryWriteResult {
            cursor: 1,
            changes: vec![SetKeyResult {
                layer: 0,
                row: 0,
                col: 0,
                before: 4,
                after: 5,
                written: true,
            }],
            approval_id: None,
        }),
        _ => Err(ErrorBody::new(ErrorCode::Internal, "想定外")),
    }));
    let o = atelier(&mock, &["undo", "--json"], false, None, "");
    assert_eq!(o.code, 0, "{}", o.err);
    assert!(!o.err.contains("承認を待っています"), "undo は承認を待たない");
    let o = atelier(&mock, &["redo", "--timeout", "45"], false, None, "");
    assert_eq!(o.code, 0, "{}", o.err);
    assert!(o.err.contains("承認を待っています"));
    let seen = mock.seen.lock().unwrap();
    let waits: Vec<Option<u32>> = seen
        .iter()
        .filter_map(|(r, _)| match r {
            Request::HistoryUndoNow(p) | Request::HistoryRedoNow(p) => Some(p.wait_secs),
            _ => None,
        })
        .collect();
    assert_eq!(waits, vec![None, Some(45)]);
}

#[test]
fn guide_and_help_work_without_a_daemon() {
    let mock = Mock {
        dir: unique_dir(),
        seen: Arc::default(),
    };
    let o = atelier(&mock, &["guide"], false, None, "");
    assert_eq!(o.code, 0);
    assert!(o.out.contains("export → 編集 → diff → apply") && o.out.contains("終了コード"));
    let o = atelier(&mock, &["--help"], false, None, "");
    assert_eq!(o.code, 0);
    assert!(o.out.contains("keymap"));
    let o = atelier(&mock, &["keymap", "apply", "--help"], false, None, "");
    assert_eq!(o.code, 0);
    assert!(o.out.contains("例:"), "全サブコマンドに実行例がある");
    let o = atelier(&mock, &["nope"], false, None, "");
    assert_eq!(o.code, 2);
}

#[test]
fn watch_never_forwards_text_from_macro_events() {
    let ev = Event::MacroExecuted(MacroExecuted {
        id: "m1".into(),
        ok: false,
        error_code: Some(ErrorCode::ExecutionFailed),
        message: Some("貼り付けたパスワード hunter2".into()),
    });
    let v = atelier_cli::commands::watch_line(&ev).unwrap().to_string();
    assert!(!v.contains("hunter2") && !v.contains("message"), "{v}");
    assert!(v.contains("m1") && v.contains("execution_failed"));
}

// ---------------------------------------------------------------------------
// macro
// ---------------------------------------------------------------------------

fn macro_dto() -> MacroDto {
    MacroDto {
        id: "hello".into(),
        name: "あいさつ".into(),
        actions: vec![MacroActionDto::RunCommand {
            command: "echo hello".into(),
            timeout_ms: None,
        }],
    }
}

fn file_text(dto: &MacroDto) -> String {
    serde_json::to_string_pretty(dto).unwrap()
}

/// `hello` が1つ保存されている偽デーモン。
fn macro_handler() -> Handler {
    Box::new(|req, _| match req {
        Request::MacroList => ok(&MacroListResult {
            macros: vec![MacroSummary {
                id: "hello".into(),
                name: "あいさつ".into(),
                revision: "rev1".into(),
                status: ApprovalStatus::Approved,
                action_count: 1,
                message: None,
            }],
        }),
        Request::MacroGet(_) => ok(&MacroGetResult {
            definition: macro_dto(),
            revision: "rev1".into(),
            status: ApprovalStatus::Approved,
        }),
        Request::MacroPlan(p) => {
            let (op, id, after) = match p {
                MacroPlanParams::Create { definition } => (MacroOp::Create, &definition.id, Some(definition)),
                MacroPlanParams::Update { definition, .. } => {
                    (MacroOp::Update, &definition.id, Some(definition))
                }
                MacroPlanParams::Delete { id, .. } => (MacroOp::Delete, id, None),
            };
            ok(&MacroPlanResult {
                plan_id: "plan1".into(),
                op,
                id: id.clone(),
                base_revision: None,
                expires_in_ms: 600_000,
                before: (op != MacroOp::Create).then(|| file_text(&macro_dto())),
                after: after.map(file_text),
                actions: vec![],
                macros: vec![],
                used_by: vec![],
            })
        }
        Request::MacroRequestApply(p) => {
            assert_eq!(p.plan_id, "plan1");
            ok(&MacroApplyResult {
                op: MacroOp::Update,
                id: "hello".into(),
                revision: Some("rev2".into()),
            })
        }
        Request::MacroTest(p) => ok(&MacroTestResult {
            id: p.id.clone(),
            duration_ms: 1,
        }),
        Request::MacroRequestTest(p) => ok(&MacroTestResult {
            id: p.id.clone(),
            duration_ms: 1,
        }),
        _ => Err(ErrorBody::new(ErrorCode::Internal, "想定外の要求")),
    })
}

fn methods(mock: &Mock) -> Vec<&'static str> {
    mock.seen
        .lock()
        .unwrap()
        .iter()
        .map(|(r, _)| r.method())
        .collect()
}

#[test]
fn macro_export_round_trips_and_diff_shows_nothing_until_edited() {
    let mock = start(macro_handler());
    let o = atelier(&mock, &["macro", "export", "hello"], false, None, "");
    assert_eq!(o.code, 0, "{}", o.err);
    assert!(o.out.contains("revision: rev1") && o.out.contains("command: echo hello"));
    let f = write_yaml(&mock, "m.yaml", &o.out);
    let o = atelier(&mock, &["macro", "diff", &f, "--json"], false, None, "");
    let v: Value = serde_json::from_str(o.out.trim()).unwrap();
    assert_eq!(v["changed"], false, "{}", o.out);
    let o = atelier(&mock, &["macro", "apply", &f], false, None, "");
    assert_eq!(o.code, 0, "{}", o.err);
    assert!(!methods(&mock).contains(&"macro.request_apply"));
}

#[test]
fn macro_writes_always_go_through_approval_even_with_yes() {
    for (tty, agent) in [(true, None), (false, None), (true, Some("1"))] {
        let mock = start(macro_handler());
        let text =
            "revision: rev1\nid: hello\nname: あいさつ\nactions:\n- type: run_command\n  command: echo bye\n";
        let f = write_yaml(&mock, "m.yaml", text);
        for args in [
            vec!["macro", "apply", &f, "--yes", "--timeout", "30"],
            vec!["macro", "delete", "hello", "--yes"],
        ] {
            let o = atelier(&mock, &args, tty, agent, "y\n");
            assert_eq!(o.code, 0, "{}", o.err);
            assert!(o.err.contains("--yes では承認を飛ばせません"), "{}", o.err);
            assert!(o.err.contains("承認を待っています"), "{}", o.err);
        }
        let m = methods(&mock);
        assert_eq!(m.iter().filter(|m| **m == "macro.request_apply").count(), 2);
        assert!(
            !m.contains(&"macro.apply"),
            "GUI 向けの書き込み口は使わない: {m:?}"
        );
    }
}

#[test]
fn macro_test_asks_for_approval_only_when_agentic() {
    let mock = start(macro_handler());
    let o = atelier(&mock, &["macro", "test", "hello"], true, None, "");
    assert_eq!(o.code, 0, "{}", o.err);
    assert_eq!(methods(&mock).last(), Some(&"macro.test"));
    for (tty, agent) in [(false, None), (true, Some("1"))] {
        let o = atelier(&mock, &["macro", "test", "hello", "--yes"], tty, agent, "");
        assert_eq!(o.code, 0, "{}", o.err);
        assert_eq!(methods(&mock).last(), Some(&"macro.request_test"));
    }
}

#[test]
fn macro_apply_without_revision_does_not_overwrite_for_agents() {
    let mock = start(macro_handler());
    let text = "id: hello\nname: x\nactions:\n- type: delay\n  ms: 1\n";
    let f = write_yaml(&mock, "m.yaml", text);
    let o = atelier(&mock, &["macro", "apply", &f], false, None, "");
    assert_eq!(o.code, 2, "{}", o.err);
    assert!(!methods(&mock).contains(&"macro.plan"));
}

#[test]
fn macro_errors_have_exit_codes_and_macro_hints() {
    for (code, exit) in [
        (ErrorCode::ApprovalRejected, 6),
        (ErrorCode::ApprovalTimeout, 7),
        (ErrorCode::Conflict, 9),
        (ErrorCode::HashMismatch, 1),
    ] {
        let mock = start(Box::new(move |req, _| match req {
            Request::MacroRequestTest(_) => Err(ErrorBody::new(code, "m")),
            _ => unreachable!(),
        }));
        let o = atelier(&mock, &["macro", "test", "hello"], false, None, "");
        assert_eq!(o.code, exit, "{code:?}: {}", o.err);
        assert!(o.err.contains("ヒント") && !o.err.contains("keymap"), "{}", o.err);
    }
}

#[test]
fn watch_hides_the_contents_of_macro_approvals() {
    let pending = PendingDto {
        id: "p1".into(),
        at: "t".into(),
        expires_at: "t".into(),
        expires_in_secs: 1,
        source: HistorySource::Agent,
        method: "macro.request_apply".into(),
        command: "macro apply hello".into(),
        summary: "s".into(),
        keyboard_uid: String::new(),
        changed_count: 0,
        changes: vec![],
        findings: vec![],
        macro_review: Some(Box::new(MacroReview {
            kind: MacroReviewKind::Save,
            id: "hello".into(),
            name: "あいさつ".into(),
            before: None,
            after: Some("SECRET".into()),
            actions: vec![],
            macros: vec![],
            used_by: vec![],
            digest: "d".into(),
        })),
    };
    let line = atelier_cli::commands::watch_line(&Event::ApprovalCreated(pending)).unwrap();
    assert!(!line.to_string().contains("SECRET"), "{line}");
    assert_eq!(line["data"]["macro"]["id"], "hello");
}

// ---------------------------------------------------------------------------
// 試し打ち
// ---------------------------------------------------------------------------

fn trial_status() -> TrialStatus {
    TrialStatus {
        keyboard_uid: "1122334455667788".into(),
        seconds: 60,
        remaining_secs: 42,
        changed_count: 1,
    }
}

fn trial_handler() -> Handler {
    Box::new(|req, _| match req {
        Request::TrialGet => ok(&TrialGetResult {
            trial: Some(trial_status()),
        }),
        Request::KeymapGet => ok(&keymap()),
        Request::KeymapApply(p) => {
            let mut r = applied(&[(0, 0, 0, 4, 5)], p.dry_run != Some(true));
            r.trial = p.trial_secs.map(|_| trial_status());
            ok(&r)
        }
        Request::KeyboardGet => ok(&KeyboardStatus {
            status: KeyboardState::Connected,
            message: None,
            keyboard: None,
        }),
        Request::VialModeGet => ok(&VialMode { active: false }),
        Request::ApprovalList => ok(&ApprovalListResult { pending: vec![] }),
        _ => Err(ErrorBody::new(ErrorCode::Internal, "想定外の要求")),
    })
}

/// 偽デーモンに届いた apply（書く方）の `trial_secs`。
fn sent_trial_secs(mock: &Mock) -> Vec<Option<u32>> {
    mock.seen
        .lock()
        .unwrap()
        .iter()
        .filter_map(|(r, _)| match r {
            Request::KeymapApply(p) if p.dry_run != Some(true) => Some(p.trial_secs),
            _ => None,
        })
        .collect()
}

#[test]
fn trial_defaults_to_60_seconds_and_reports_the_rest() {
    let mock = start(trial_handler());
    let file = write_yaml(&mock, "km.yaml", EDIT);
    let o = atelier(
        &mock,
        &["keymap", "apply", &file, "--trial", "--json"],
        false,
        None,
        "",
    );
    assert_eq!(o.code, 0, "{}{}", o.out, o.err);
    let v: Value = serde_json::from_str(o.out.trim()).unwrap();
    assert_eq!(v["trial"]["remaining_secs"], 42);

    let o = atelier(
        &mock,
        &["keymap", "apply", &file, "--trial", "120", "--yes"],
        true,
        None,
        "",
    );
    assert!(o.out.contains("試し打ち中: 残り 42 秒"), "{}", o.out);
    let o = atelier(&mock, &["keymap", "apply", &file, "--yes"], true, None, "");
    assert!(!o.out.contains("試し打ち"), "{}", o.out);
    assert_eq!(sent_trial_secs(&mock), [Some(60), Some(120), None]);
}

#[test]
fn trial_seconds_out_of_range_are_a_usage_error() {
    let mock = start(trial_handler());
    for secs in ["4", "601"] {
        let o = atelier(
            &mock,
            &["keymap", "apply", "km.yaml", "--trial", secs],
            true,
            None,
            "",
        );
        assert_eq!(o.code, 2, "{}", o.err);
    }
    assert!(mock.seen.lock().unwrap().is_empty());
}

#[test]
fn trial_is_not_written_by_an_old_daemon() {
    // 古いデーモンは trial.get を知らず、trial_secs を無視して書いてしまう
    let mock = start(plain_handler());
    let file = write_yaml(&mock, "km.yaml", EDIT);
    let o = atelier(&mock, &["keymap", "apply", &file, "--trial"], false, None, "");
    assert_eq!(o.code, 1, "{}", o.err);
    assert!(sent_trial_secs(&mock).is_empty());
}

#[test]
fn status_shows_the_trial() {
    let mock = start(trial_handler());
    let o = atelier(&mock, &["status"], true, None, "");
    assert!(o.out.contains("残り 42 秒"), "{}{}", o.out, o.err);
    let o = atelier(&mock, &["status", "--json"], true, None, "");
    let v: Value = serde_json::from_str(o.out.trim()).unwrap();
    assert_eq!(v["trial"]["changed_count"], 1);
}

#[test]
fn writes_during_a_trial_are_explained() {
    let mock = start(Box::new(|req, _| match req {
        Request::KeymapGet => ok(&keymap()),
        _ => Err(ErrorBody::new(
            ErrorCode::Conflict,
            "試し打ち中です（残り 9 秒）。維持するか戻してから、もう一度実行してください",
        )
        .with_data(&TrialActiveData {
            trial_active: true,
            remaining_secs: 9,
        })),
    }));
    let file = write_yaml(&mock, "km.yaml", EDIT);
    let o = atelier(&mock, &["keymap", "apply", &file], false, None, "");
    assert_eq!(o.code, 9);
    assert!(
        o.err.contains("TRIAL_ACTIVE") && o.err.contains("戻してから"),
        "{}",
        o.err
    );
}

// ---------------------------------------------------------------------------
// diag / layout / keycodes / keymap show / vial-mode / audio sessions
// ---------------------------------------------------------------------------

fn parse_json(o: &Out) -> Value {
    serde_json::from_str(o.out.trim()).unwrap_or_else(|e| panic!("{e}: {}{}", o.out, o.err))
}

fn no_daemon() -> Mock {
    Mock {
        dir: unique_dir(),
        seen: Arc::default(),
    }
}

fn keyboard_status(vial_protocol: Option<u32>) -> KeyboardStatus {
    KeyboardStatus {
        status: if vial_protocol.is_some() {
            KeyboardState::Connected
        } else {
            KeyboardState::NotFound
        },
        message: None,
        keyboard: vial_protocol.map(|vial_protocol| KeyboardInfo {
            name: "k".into(),
            manufacturer: None,
            product: None,
            vendor_id: 1,
            product_id: 2,
            path: "p".into(),
            via_protocol: 9,
            vial_protocol,
            keyboard_uid: "00".into(),
        }),
    }
}

fn refusing(code: ErrorCode) -> Mock {
    start(Box::new(move |_, _| Err(ErrorBody::new(code, "理由"))))
}

#[test]
fn diag_shows_versions_and_remedies() {
    let mock = start(Box::new(|req, _| match req {
        Request::DiagnosticsGet => ok(&Diagnostics {
            hid: Check::error("not_found", "見つかりません"),
            audio: Check::ok(),
            udev: Check::not_applicable(),
            uinput: Some(Check::error("permission_denied", "書けません")),
        }),
        _ => unreachable!(),
    }));
    let o = atelier(&mock, &["diag"], true, None, "");
    assert_eq!(o.code, 0, "{}", o.err);
    for text in [
        "デーモン: 0.1.0",
        "NG    キーボード (HID)",
        "対処: キーボードを接続",
        "OK    音声",
        "udev ルール（この OS では不要）",
    ] {
        assert!(o.out.contains(text), "{text}: {}", o.out);
    }
    let v = parse_json(&atelier(&mock, &["diag", "--json"], false, None, ""));
    assert_eq!(v["daemon_version"], "0.1.0");
    assert_eq!(v["cli_version"], env!("CARGO_PKG_VERSION"));
    assert_eq!(v["checks"]["hid"]["code"], "not_found");
    assert!(v["checks"]["hid"]["hint"].as_str().unwrap().contains("接続"));
    assert_eq!(v["checks"]["audio"]["status"], "ok");

    assert_eq!(atelier(&no_daemon(), &["diag"], true, None, "").code, 3);
}

#[test]
fn layout_and_show_print_the_keymap() {
    let mock = start(plain_handler());
    let o = atelier(&mock, &["layout"], true, None, "");
    assert_eq!(o.code, 0, "{}", o.err);
    assert!(o.out.contains("R0C0") && o.out.contains("3 キー"), "{}", o.out);
    let v = parse_json(&atelier(&mock, &["layout", "--json"], false, None, ""));
    let sides: Vec<&str> = v["keys"]
        .as_array()
        .unwrap()
        .iter()
        .map(|k| k["side_by_x"].as_str().unwrap())
        .collect();
    assert_eq!(sides, ["left", "center", "right"]);
    assert_eq!(v["keys"][0]["label"], "A");

    let o = atelier(&mock, &["keymap", "show", "--layer", "0"], true, None, "");
    assert_eq!(o.code, 0, "{}", o.err);
    assert!(o.out.contains("[ A  ][ B  ][ C  ]"), "{}", o.out);
    assert!(!o.out.contains("レイヤー 1"));
    let v = parse_json(&atelier(&mock, &["keymap", "show", "--json"], false, None, ""));
    assert_eq!(v["layers"].as_array().unwrap().len(), 2);
    assert_eq!(v["layers"][1]["ascii"], "[ __ ][ __ ][ __ ]\n");
    assert_eq!(v["layers"][0]["keys"]["R0C2"], "KC_C");

    let o = atelier(
        &mock,
        &["keymap", "show", "--layer", "2", "--json"],
        false,
        None,
        "",
    );
    assert_eq!(o.code, 2);
    assert_eq!(parse_json(&o)["error"]["code"], "INVALID_ARGS");
}

#[test]
fn reading_commands_report_missing_keyboard_vial_mode_and_daemon() {
    for args in [&["layout"][..], &["keymap", "show"]] {
        for (code, exit, name) in [
            (ErrorCode::NotConnected, 4, "NO_KEYBOARD"),
            (ErrorCode::VialModeActive, 5, "VIAL_MODE"),
        ] {
            let mut args = args.to_vec();
            args.push("--json");
            let o = atelier(&refusing(code), &args, false, None, "");
            assert_eq!(o.code, exit, "{args:?}");
            let v = parse_json(&o);
            assert_eq!(v["error"]["code"], name);
            assert!(!v["error"]["hint"].as_str().unwrap().is_empty());
        }
        assert_eq!(atelier(&no_daemon(), args, true, None, "").code, 3);
    }
}

#[test]
fn keycodes_follow_the_keyboard_version_and_work_offline() {
    let mo = |mock: &Mock| {
        parse_json(&atelier(
            mock,
            &["keycodes", "--search", "MO(n)", "--json"],
            false,
            None,
            "",
        ))
    };
    let v5 = start(Box::new(|_, _| ok(&keyboard_status(Some(5)))));
    let v = mo(&v5);
    assert_eq!(v["keycode_version"], 5);
    assert_eq!(v["keycodes"][0]["hex"], "0x5100");

    for mock in [start(Box::new(|_, _| ok(&keyboard_status(None)))), no_daemon()] {
        let v = mo(&mock);
        assert_eq!(
            (v["keycode_version"].clone(), v["from_keyboard"].clone()),
            (json!(6), json!(false))
        );
        assert_eq!(v["keycodes"][0]["hex"], "0x5220");
    }

    let o = atelier(&no_daemon(), &["keycodes", "--search", "音量"], true, None, "");
    assert_eq!(o.code, 0);
    assert!(
        o.out.contains("KC_VOLU") && o.out.contains("KC_VOLD"),
        "{}",
        o.out
    );
    assert!(!o.out.contains("KC_A "), "{}", o.out);
}

#[test]
fn vial_mode_is_sent_as_is_and_errors_pass_through() {
    let mock = start(Box::new(|req, _| match req {
        Request::VialModeSet(p) => ok(p),
        _ => unreachable!(),
    }));
    let o = atelier(&mock, &["vial-mode", "on"], true, None, "");
    assert!(o.out.contains("オン"), "{}{}", o.out, o.err);
    let v = parse_json(&atelier(&mock, &["vial-mode", "off", "--json"], false, None, ""));
    assert_eq!(v["vial_mode"], false);
    let sent: Vec<Request> = mock.seen.lock().unwrap().iter().map(|(r, _)| r.clone()).collect();
    assert_eq!(
        sent,
        [
            Request::VialModeSet(VialMode { active: true }),
            Request::VialModeSet(VialMode { active: false })
        ]
    );

    // 試し打ちを戻せないときのエラー文はそのまま出す
    let failing = start(Box::new(|_, _| {
        Err(ErrorBody::new(
            ErrorCode::DeviceError,
            "試し打ちを元に戻せないので、Vialモードに入りません: x",
        ))
    }));
    let o = atelier(&failing, &["vial-mode", "on"], true, None, "");
    assert_eq!(o.code, 1);
    assert!(
        o.err
            .contains("試し打ちを元に戻せないので、Vialモードに入りません: x"),
        "{}",
        o.err
    );

    let old = refusing(ErrorCode::PermissionDenied);
    let o = atelier(&old, &["vial-mode", "on"], true, None, "");
    assert!(o.err.contains("デーモンが古い"), "{}", o.err);
    assert_eq!(
        atelier(&no_daemon(), &["vial-mode", "on"], true, None, "").code,
        3
    );
}

#[test]
fn audio_sessions_lists_apps() {
    let mock = start(Box::new(|req, _| match req {
        Request::AudioList => ok(&AudioState {
            apps: vec![AudioApp {
                id: "firefox".into(),
                name: "Firefox".into(),
                volume: 80,
                muted: true,
                streams: 2,
            }],
            error: None,
        }),
        _ => unreachable!(),
    }));
    let o = atelier(&mock, &["audio", "sessions"], true, None, "");
    assert!(
        o.out.contains("firefox") && o.out.contains("80% ミュート"),
        "{}{}",
        o.out,
        o.err
    );
    let v = parse_json(&atelier(&mock, &["audio", "sessions", "--json"], false, None, ""));
    assert_eq!(v["apps"][0]["id"], "firefox");

    let empty = start(Box::new(|_, _| ok(&AudioState::default())));
    let o = atelier(&empty, &["audio", "sessions"], true, None, "");
    assert!(o.out.contains("再生中のアプリはありません"), "{}", o.out);

    let o = atelier(
        &refusing(ErrorCode::Internal),
        &["audio", "sessions"],
        true,
        None,
        "",
    );
    assert_eq!(o.code, 1);
    assert!(o.err.contains("atelier diag"), "{}", o.err);
}

// ---------------------------------------------------------------------------
// --no-wait と pending status（ipc.md §4.41・§4.42）
// ---------------------------------------------------------------------------

/// `no_wait` を知っているデーモン。`approval.status` は ID ごとに違う状態を返す。
fn no_wait_handler() -> Handler {
    Box::new(|req, _| match req {
        Request::KeymapGet => ok(&keymap()),
        Request::KeymapApply(_) | Request::HistoryRedoNow(_) | Request::MacroRequestTest(_) => {
            ok(&QueuedResult {
                queued: Queued {
                    approval_id: "p1".into(),
                    expires_in_secs: 30,
                },
            })
        }
        Request::ApprovalStatus(p) => {
            let state = match p.id.as_str() {
                "p1" => ApprovalState::Pending,
                "p2" => ApprovalState::Approved,
                "p3" => ApprovalState::Rejected,
                "p4" => ApprovalState::Expired,
                "p5" => ApprovalState::Failed,
                _ => return Err(ErrorBody::new(ErrorCode::NotFound, "記録はありません")),
            };
            ok(&ApprovalStatusResult {
                id: p.id.clone(),
                state,
                message: None,
                expires_in_secs: (state == ApprovalState::Pending).then_some(12),
            })
        }
        _ => Err(ErrorBody::new(ErrorCode::Internal, "想定外の要求")),
    })
}

#[test]
fn no_wait_returns_the_pending_id_and_says_nothing_is_written() {
    let mock = start(no_wait_handler());
    let args = [
        "keymap",
        "set",
        "0",
        "0,0",
        "KC_B",
        "--no-wait",
        "--timeout",
        "30",
    ];
    let o = atelier(&mock, &args, false, None, "");
    assert_eq!(o.code, 0, "{}", o.err);
    assert!(
        o.out.contains("まだ書いていません") && o.out.contains("atelier pending status p1"),
        "{}",
        o.out
    );
    assert!(!o.err.contains("承認を待っています"), "{}", o.err);
    let seen = mock.seen.lock().unwrap();
    assert!(seen.iter().any(|(r, _)| matches!(r,
        Request::KeymapApply(p) if p.no_wait && p.wait_secs == Some(30))));
    drop(seen);

    for args in [
        ["redo", "--no-wait", "--json"].as_slice(),
        ["macro", "test", "hello", "--no-wait", "--json"].as_slice(),
    ] {
        let o = atelier(&mock, args, false, None, "");
        assert_eq!(o.code, 0, "{}", o.out);
        let v = parse_json(&o);
        assert_eq!(
            (&v["queued"], &v["applied"], &v["approval_id"]),
            (&json!(true), &json!(false), &json!("p1"))
        );
    }
}

#[test]
fn no_wait_is_not_requested_from_an_old_daemon() {
    let mock = start(Box::new(|req, _| match req {
        Request::KeymapGet => ok(&keymap()),
        _ => Err(ErrorBody::new(ErrorCode::UnknownMethod, "unknown method")),
    }));
    let o = atelier(
        &mock,
        &["keymap", "set", "0", "0,0", "KC_B", "--no-wait"],
        false,
        None,
        "",
    );
    assert_eq!(o.code, 1);
    assert!(!methods(&mock).contains(&"keymap.apply"));
}

#[test]
fn pending_status_exit_codes_follow_the_state() {
    let mock = start(no_wait_handler());
    for (id, state, code) in [
        ("p1", "pending", 0),
        ("p2", "approved", 0),
        ("p3", "rejected", 6),
        ("p4", "expired", 7),
        ("p5", "failed", 1),
    ] {
        let o = atelier(&mock, &["pending", "status", id, "--json"], false, None, "");
        assert_eq!(o.code, code, "{}", o.out);
        let v = parse_json(&o);
        assert_eq!((&v["ok"], &v["state"]), (&json!(true), &json!(state)));
    }
    let o = atelier(&mock, &["pending", "status", "p1"], false, None, "");
    assert!(o.out.contains("残り 12 秒"), "{}", o.out);
    let o = atelier(&mock, &["pending", "status", "p9"], false, None, "");
    assert_eq!(o.code, 1);
    assert!(
        o.err.contains("NOT_FOUND") && o.err.contains("再起動"),
        "{}",
        o.err
    );
}
