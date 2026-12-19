//! マクロの実行（ipc.md §4.12・§5.6）。
//!
//! 実行は専用のスレッド（"macro-exec"）1本で、届いた順に1つずつ行う。
//! - デーモン本体（HID・IPC を扱う `App` のスレッド）は実行を待たない。`transform_paste` が数十秒かかっても止まらない
//! - 1本にしているのは、2つのマクロのキー送信やクリップボード操作が混ざらないようにするため
//!
//! 実行の直前に必ず照合する（ガードレールはデーモン側の1枚）:
//! 1. `.atmacro` の内容が承認記録と同じか（直接書き換えられたものは動かさない）
//! 2. 呼ぶユーザー定義アクションのディレクトリが承認記録と同じか（マクロの開始前と、そのアクションの直前の2回）
//!
//! **テキスト・クリップボード・コマンドの出力は、ログ・イベント・応答に出さない**（上位 G9）。

use std::path::PathBuf;
use std::sync::mpsc::{self, Sender};
use std::thread;
use std::time::{Duration, Instant};

use atelier_core::macros::{
    Action, ActionDef, CUSTOM_ACTION_TIMEOUT_MS, Macro, USAGE_C, USAGE_LCTRL, USAGE_V, check_custom_params,
    key_usage, param_env,
};
use atelier_ipc::message::{
    ActionChanged, ApprovalStatus, ErrorBody, ErrorCode, Event, MacroExecuted, MacroTestResult,
};
use atelier_ipc::server::Broadcaster;
use serde_json::Value;

use super::store::Store;
use super::{inspect_action, load_macro};
use crate::platform::{
    Clipboard, CommandKind, CommandOutput, CommandSpec, PlatformAdapter, PlatformError, script_for_this_os,
};

/// クリップボードに入れてから貼り付けるまで待つ時間。
const SET_WAIT: Duration = Duration::from_millis(50);
/// `Ctrl+C` を送ってからクリップボードを読むまで待つ時間。
const COPY_WAIT: Duration = Duration::from_millis(150);
/// `Ctrl+V` を送ってから元の内容に戻すまで待つ時間（相手のアプリが読み終わるのを待つ）。
const PASTE_WAIT: Duration = Duration::from_millis(250);

/// 実行が終わったら呼ぶ関数（応答を返す）。
///
/// `Box<dyn FnOnce(...) + Send>` は「1回だけ呼べて、別スレッドへ渡せるクロージャ」。
/// Dart の `void Function(Result)` をスレッド越しに渡すイメージ。IPC の接続（`Connection`）を中に閉じ込めて使う。
pub type Reply = Box<dyn FnOnce(Result<Value, ErrorBody>) + Send>;

/// 実行の依頼1件。
pub struct Job {
    pub id: String,
    pub reply: Reply,
}

/// 実行中のエラー。`message` には中身を入れない。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ExecError {
    pub code: ErrorCode,
    pub message: String,
}

impl ExecError {
    fn new(code: ErrorCode, message: impl Into<String>) -> Self {
        Self {
            code,
            message: message.into(),
        }
    }

    fn from_platform(e: PlatformError) -> Self {
        let code = match &e {
            PlatformError::Unsupported(_) => ErrorCode::Unsupported,
            PlatformError::PermissionDenied(_) => ErrorCode::PermissionDenied,
            PlatformError::NotFound(_) | PlatformError::Failed(_) => ErrorCode::ExecutionFailed,
            PlatformError::Timeout(_) => ErrorCode::Timeout,
        };
        Self::new(code, e.to_string())
    }

    /// 「何番目のどのアクションで」を前に付ける。
    fn at(self, index: usize, action: &Action) -> Self {
        Self::new(
            self.code,
            format!(
                "{} 番目のアクション（{}）: {}",
                index + 1,
                action.type_name(),
                self.message
            ),
        )
    }
}

impl From<PlatformError> for ExecError {
    fn from(e: PlatformError) -> Self {
        Self::from_platform(e)
    }
}

/// 実行スレッドを起動し、依頼を入れる口を返す。
///
/// `platform` と `store` はスレッドへ move する（以後このスレッドだけが使う）。
pub fn spawn(store: Store, mut platform: Box<dyn PlatformAdapter>, broadcaster: Broadcaster) -> Sender<Job> {
    let (tx, rx) = mpsc::channel::<Job>();
    thread::Builder::new()
        .name("macro-exec".into())
        .spawn(move || {
            for job in rx {
                let outcome = run_and_report(&store, platform.as_mut(), &broadcaster, &job.id);
                (job.reply)(outcome);
            }
        })
        .expect("マクロ実行スレッドを起動できません");
    tx
}

/// 1件実行して、`macro.executed` を送り、応答の中身を返す。
pub fn run_and_report(
    store: &Store,
    platform: &mut dyn PlatformAdapter,
    broadcaster: &Broadcaster,
    id: &str,
) -> Result<Value, ErrorBody> {
    let start = Instant::now();
    let result = execute(store, platform, broadcaster, id);
    let duration_ms = start.elapsed().as_millis() as u64;
    match result {
        Ok(()) => {
            log::info!("マクロ {id} を実行しました（{duration_ms} ms）");
            broadcaster.send(&Event::MacroExecuted(MacroExecuted {
                id: id.into(),
                ok: true,
                error_code: None,
                message: None,
            }));
            Ok(serde_json::to_value(MacroTestResult {
                id: id.into(),
                duration_ms,
            })
            .expect("serialize"))
        }
        Err(e) => {
            log::warn!("マクロ {id} が失敗しました: {:?} {}", e.code, e.message);
            broadcaster.send(&Event::MacroExecuted(MacroExecuted {
                id: id.into(),
                ok: false,
                error_code: Some(e.code),
                message: Some(e.message.clone()),
            }));
            Err(ErrorBody::new(e.code, e.message))
        }
    }
}

/// 承認済みのユーザー定義アクション（実行してよいと確かめたもの）。
struct VerifiedAction {
    def: ActionDef,
    dir: PathBuf,
}

/// マクロを読み、照合して、順に実行する。
pub fn execute(
    store: &Store,
    platform: &mut dyn PlatformAdapter,
    broadcaster: &Broadcaster,
    id: &str,
) -> Result<(), ExecError> {
    let mac = verified_macro(store, id)?;
    // 呼ぶアクションを先に全部確かめる（途中まで動いてから止まるのを減らす）
    for action_id in mac.custom_action_ids() {
        verify_action(store, broadcaster, &action_id)?;
    }
    for (i, action) in mac.actions.iter().enumerate() {
        run_action(store, platform, broadcaster, action).map_err(|e| e.at(i, action))?;
    }
    Ok(())
}

fn internal(e: std::io::Error) -> ExecError {
    ExecError::new(ErrorCode::Internal, format!("ファイルを読めません: {e}"))
}

/// `.atmacro` を読み、承認記録と照合する。
fn verified_macro(store: &Store, id: &str) -> Result<Macro, ExecError> {
    let approvals = store.load_approvals();
    let Some(loaded) = load_macro(store, &approvals, id).map_err(internal)? else {
        return Err(ExecError::new(
            ErrorCode::NotFound,
            format!("マクロ {id} がありません"),
        ));
    };
    let (mac, _) = loaded.parsed.map_err(|e| {
        ExecError::new(
            ErrorCode::InvalidDefinition,
            format!("{id}.atmacro を読めません: {e}"),
        )
    })?;
    match loaded.status {
        ApprovalStatus::Approved => Ok(mac),
        ApprovalStatus::Unapproved => Err(ExecError::new(
            ErrorCode::ApprovalRequired,
            format!("マクロ {id} は承認されていません"),
        )),
        _ => Err(ExecError::new(
            ErrorCode::HashMismatch,
            format!("マクロ {id} は承認後に書き換えられています。保存し直して承認してください"),
        )),
    }
}

/// ユーザー定義アクションのディレクトリを読み、承認記録と照合する。
/// ハッシュが違えば `action.changed`（`modified`）を送る。
fn verify_action(store: &Store, broadcaster: &Broadcaster, id: &str) -> Result<VerifiedAction, ExecError> {
    let approvals = store.load_approvals();
    let Some(a) = inspect_action(store, &approvals, id).map_err(internal)? else {
        return Err(ExecError::new(
            ErrorCode::NotFound,
            format!("アクション {id} がありません"),
        ));
    };
    match a.status {
        ApprovalStatus::Approved => {
            let def = a
                .def
                .map_err(|e| ExecError::new(ErrorCode::InvalidDefinition, e))?;
            Ok(VerifiedAction {
                def,
                dir: store.action_dir(id),
            })
        }
        ApprovalStatus::Unapproved => Err(ExecError::new(
            ErrorCode::ApprovalRequired,
            format!("アクション {id} は承認されていません"),
        )),
        ApprovalStatus::Modified => {
            let message = "承認後にファイルが変わりました。再承認が必要です".to_string();
            broadcaster.send(&Event::ActionChanged(ActionChanged {
                id: id.into(),
                status: ApprovalStatus::Modified,
                message: Some(message.clone()),
            }));
            Err(ExecError::new(
                ErrorCode::HashMismatch,
                format!("アクション {id} は承認後にファイルが変わっています。再承認してください"),
            ))
        }
        ApprovalStatus::Invalid | ApprovalStatus::Removed => Err(ExecError::new(
            ErrorCode::InvalidDefinition,
            format!("アクション {id} を読めません: {}", a.message.unwrap_or_default()),
        )),
    }
}

fn check_exit(out: &CommandOutput) -> Result<(), ExecError> {
    match out.code {
        Some(0) => Ok(()),
        Some(c) => Err(ExecError::new(
            ErrorCode::ExecutionFailed,
            format!("コマンドが終了コード {c} で終了しました"),
        )),
        None => Err(ExecError::new(
            ErrorCode::ExecutionFailed,
            "コマンドがシグナルで終了しました",
        )),
    }
}

fn run_action(
    store: &Store,
    platform: &mut dyn PlatformAdapter,
    broadcaster: &Broadcaster,
    action: &Action,
) -> Result<(), ExecError> {
    match action {
        Action::SendKeys { keys } => {
            // 検証済みなので必ず引ける
            let usages: Vec<u8> = keys.iter().filter_map(|k| key_usage(k)).collect();
            platform.send_chord(&usages)?;
        }
        Action::PasteText { text } => {
            let content = Clipboard::text(text);
            with_clipboard_restored(platform, |p| paste(p, &content))?;
        }
        Action::OpenApp { app } => platform.open_app(app)?,
        Action::RunCommand { command, timeout_ms } => {
            let out = platform.run(&CommandSpec {
                kind: CommandKind::Shell(command.clone()),
                cwd: None,
                env: Vec::new(),
                stdin: None,
                capture_stdout: false,
                timeout: Duration::from_millis(*timeout_ms),
            })?;
            check_exit(&out)?;
        }
        Action::TransformPaste { command, timeout_ms } => {
            with_clipboard_restored(platform, |p| transform(p, command, *timeout_ms))?;
        }
        Action::Delay { ms } => platform.sleep(Duration::from_millis(*ms)),
        Action::Notify { text, title } => platform.notify(title.as_deref().unwrap_or("Atelier"), text)?,
        Action::Custom { action: id, params } => {
            // 実行の直前にもう一度照合する（マクロの途中で書き換えられた場合に備える）
            let v = verify_action(store, broadcaster, id)?;
            check_custom_params(&v.def, params, "params")
                .map_err(|e| ExecError::new(ErrorCode::InvalidDefinition, e))?;
            let Some(script) = script_for_this_os(&v.def.run) else {
                return Err(ExecError::new(
                    ErrorCode::Unsupported,
                    format!("アクション {id} にはこの OS 用のスクリプトがありません"),
                ));
            };
            let mut env = param_env(&v.def, params);
            env.push(("ATELIER_ACTION_ID".into(), id.clone()));
            env.push(("ATELIER_ACTION_DIR".into(), v.dir.display().to_string()));
            let out = platform.run(&CommandSpec {
                kind: CommandKind::Script(v.dir.join(script)),
                cwd: Some(v.dir.clone()),
                env,
                stdin: None,
                capture_stdout: false,
                timeout: Duration::from_millis(v.def.timeout_ms.unwrap_or(CUSTOM_ACTION_TIMEOUT_MS)),
            })?;
            check_exit(&out)?;
        }
    }
    Ok(())
}

/// 元のクリップボードを取っておき、`body` の後に（成功・失敗とも）戻す。
fn with_clipboard_restored(
    platform: &mut dyn PlatformAdapter,
    body: impl FnOnce(&mut dyn PlatformAdapter) -> Result<(), ExecError>,
) -> Result<(), ExecError> {
    let original = platform.read_clipboard()?;
    let result = body(platform);
    let restored = platform.write_clipboard(original.as_ref());
    // 本体の失敗を優先して返す。本体が成功して戻すのだけ失敗したら、それを返す
    result.and(restored.map_err(ExecError::from))
}

/// クリップボードに入れて `Ctrl+V`。
fn paste(platform: &mut dyn PlatformAdapter, content: &Clipboard) -> Result<(), ExecError> {
    platform.write_clipboard(Some(content))?;
    platform.sleep(SET_WAIT);
    platform.send_chord(&[USAGE_LCTRL, USAGE_V])?;
    platform.sleep(PASTE_WAIT);
    Ok(())
}

/// `Ctrl+C` で選択をコピー → 外部コマンドの stdin → stdout を貼り付け。
fn transform(platform: &mut dyn PlatformAdapter, command: &str, timeout_ms: u64) -> Result<(), ExecError> {
    // 先に空にしておく（選択が無くて Ctrl+C が何もしなかったときに、古い内容を変換しないため）
    platform.write_clipboard(None)?;
    platform.send_chord(&[USAGE_LCTRL, USAGE_C])?;
    platform.sleep(COPY_WAIT);
    let selected = match platform.read_clipboard()? {
        Some(c) if c.is_text() && !c.data.is_empty() => c,
        _ => {
            return Err(ExecError::new(
                ErrorCode::ExecutionFailed,
                "選択されたテキストがありません",
            ));
        }
    };
    let out = platform.run(&CommandSpec {
        kind: CommandKind::Shell(command.into()),
        cwd: None,
        env: Vec::new(),
        stdin: Some(selected.data),
        capture_stdout: true,
        timeout: Duration::from_millis(timeout_ms),
    })?;
    check_exit(&out)?;
    let mut text = out.stdout;
    // 末尾の改行を1つだけ落とす（`claude -p` などは最後に改行を付けるため）
    if text.ends_with(b"\r\n") {
        text.truncate(text.len() - 2);
    } else if text.ends_with(b"\n") {
        text.truncate(text.len() - 1);
    }
    if text.is_empty() {
        return Err(ExecError::new(
            ErrorCode::ExecutionFailed,
            "コマンドの出力が空です",
        ));
    }
    if std::str::from_utf8(&text).is_err() {
        return Err(ExecError::new(
            ErrorCode::ExecutionFailed,
            "コマンドの出力が UTF-8 のテキストではありません",
        ));
    }
    paste(
        platform,
        &Clipboard {
            mime: Clipboard::TEXT_MIME.into(),
            data: text,
        },
    )
}
