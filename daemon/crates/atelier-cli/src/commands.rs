//! 各コマンドの中身。結果は `Ctx` の `out`（標準出力）に、進捗・警告は `err`（標準エラー）に書く。
//!
//! `--json` のときは標準出力に `{"schema_version":1,"ok":true,"command":…,…}` を1つだけ出す
//! （エージェントが機械的に読める。上位仕様 7.7.3.2）。人間向けの表示は `--json` なしのとき。

use std::io::{BufRead, Write};
use std::path::PathBuf;

use atelier_core::keycode::KeycodeVersion;
use atelier_core::keycode_names::{format_keycode, parse_keycode};
use atelier_ipc::message::{
    ApplyChange, ApplyParams, ApplyResult, ApprovalIdParams, ApprovalListResult, ApprovalState,
    ApprovalStatusResult, AuditListParams, AuditListResult, CommandParams, Event, FindingDto, GuardReport,
    HistoryListResult, HistoryMoveResult, HistoryWriteResult, KeyboardStatus, KeymapResult, QueuedResult,
    Request, TrialGetResult, TrialStatus, VialMode,
};
use serde_json::{Value, json};

use crate::caller::CallerInfo;
use crate::client::Client;
use crate::error::{CliError, exit};
use crate::yaml;

/// 実行の文脈。出力先を差し替えられるように、書き込み口を持たせてある（テストで中身を確かめる）。
pub struct Ctx<'a> {
    pub json: bool,
    pub caller: CallerInfo,
    pub dir: PathBuf,
    pub out: &'a mut dyn Write,
    pub err: &'a mut dyn Write,
    pub input: &'a mut dyn BufRead,
}

pub type CmdResult = Result<(), CliError>;

impl Ctx<'_> {
    /// 成功を出す。`--json` なら `payload`（オブジェクト）に共通のキーを足して1行、人間向けなら `human` の文。
    pub fn emit(&mut self, command: &str, payload: Value, human: &str) {
        if self.json {
            let mut obj = serde_json::Map::new();
            obj.insert("schema_version".into(), json!(1));
            obj.insert("ok".into(), json!(true));
            obj.insert("command".into(), json!(command));
            if let Value::Object(m) = payload {
                obj.extend(m);
            }
            let _ = writeln!(self.out, "{}", Value::Object(obj));
        } else if !human.is_empty() {
            let _ = writeln!(self.out, "{}", human.trim_end());
        }
    }

    /// 失敗を出す（JSON は標準出力、人間向けは標準エラー）。
    pub fn emit_error(&mut self, e: &CliError) {
        if self.json {
            let mut error = json!({"code": e.code, "message": e.message, "hint": e.hint});
            if let Some(d) = &e.details {
                error["details"] = d.clone();
            }
            let _ = writeln!(
                self.out,
                "{}",
                json!({"schema_version": 1, "ok": false, "error": error})
            );
        } else {
            let _ = writeln!(self.err, "エラー [{}]: {}", e.code, e.message);
            if let Some(findings) = e
                .details
                .as_ref()
                .and_then(|d| d.get("findings"))
                .and_then(Value::as_array)
            {
                for f in findings {
                    let _ = writeln!(
                        self.err,
                        "  - {} {}: {}",
                        f["guard"].as_str().unwrap_or(""),
                        if f["blocking"].as_bool().unwrap_or(false) {
                            "拒否"
                        } else {
                            "警告"
                        },
                        f["message"].as_str().unwrap_or("")
                    );
                }
            }
            if !e.hint.is_empty() {
                let _ = writeln!(self.err, "ヒント: {}", e.hint);
            }
        }
    }

    pub(crate) fn note(&mut self, text: &str) {
        let _ = writeln!(self.err, "{text}");
    }

    pub fn connect(&self) -> Result<Client, CliError> {
        Client::connect(&self.dir, self.caller)
    }
}

pub(crate) fn to_typed<T: serde::de::DeserializeOwned>(v: Value) -> Result<T, CliError> {
    serde_json::from_value(v).map_err(|e| {
        CliError::new(
            "ERROR",
            exit::OTHER,
            format!("デーモンの応答を読めません: {e}"),
            "atelier とデーモンのバージョンが合っているか確かめてください",
        )
    })
}

pub(crate) fn call<T: serde::de::DeserializeOwned>(client: &mut Client, req: Request) -> Result<T, CliError> {
    to_typed(client.call(&req, &mut |_| {})?)
}

fn findings_json(g: &GuardReport) -> Value {
    serde_json::to_value(&g.findings).unwrap_or(Value::Null)
}

fn describe_trial(t: &TrialStatus) -> String {
    if t.remaining_secs == 0 {
        format!(
            "試し打ち: 期限切れ。キーボード {} が繋がったら元に戻します（{} キー）",
            t.keyboard_uid, t.changed_count
        )
    } else {
        format!(
            "試し打ち中: 残り {} 秒（{} キー）。GUI かトレイの［維持］が無ければ元に戻ります（すぐ戻すなら `atelier undo`）",
            t.remaining_secs, t.changed_count
        )
    }
}

// ---------------------------------------------------------------------------
// status / log / history / pending
// ---------------------------------------------------------------------------

pub fn status(ctx: &mut Ctx) -> CmdResult {
    let mut c = ctx.connect()?;
    let kb: KeyboardStatus = call(&mut c, Request::KeyboardGet)?;
    let vial: VialMode = call(&mut c, Request::VialModeGet)?;
    let pending: ApprovalListResult = call(&mut c, Request::ApprovalList)?;
    // 履歴はキーボードが繋がっているときだけ
    let history: Option<HistoryListResult> = c
        .call(&Request::HistoryList, &mut |_| {})
        .ok()
        .and_then(|v| serde_json::from_value(v).ok());
    let state = serde_json::to_value(kb.status).unwrap_or(Value::Null);
    let mut human = format!(
        "キーボード: {} {}\nVialモード: {}\n承認待ち: {} 件\n",
        state.as_str().unwrap_or(""),
        kb.keyboard
            .as_ref()
            .map_or(String::new(), |k| format!("{}（{}）", k.name, k.keyboard_uid)),
        if vial.active { "オン" } else { "オフ" },
        pending.pending.len()
    );
    // 古いデーモンは `trial.get` を知らないので、失敗は「試し打ちなし」にする
    let trial: Option<TrialStatus> = call::<TrialGetResult>(&mut c, Request::TrialGet)
        .ok()
        .and_then(|r| r.trial);
    if let Some(t) = &trial {
        human.push_str(&format!("{}\n", describe_trial(t)));
    }
    if let Some(m) = &kb.message {
        human.push_str(&format!("メッセージ: {m}\n"));
    }
    if let Some(h) = &history {
        human.push_str(&format!(
            "変更履歴: {} 件（現在地 {}）\n",
            h.entries.len(),
            h.cursor
        ));
    }
    ctx.emit(
        "status",
        json!({
            "keyboard": kb,
            "vial_mode": vial.active,
            "pending": pending.pending.len(),
            "trial": trial,
            "history": history.as_ref().map(|h| json!({"count": h.entries.len(), "cursor": h.cursor})),
        }),
        &human,
    );
    Ok(())
}

pub fn pending_list(ctx: &mut Ctx) -> CmdResult {
    let mut c = ctx.connect()?;
    let r: ApprovalListResult = call(&mut c, Request::ApprovalList)?;
    let mut human = String::new();
    for p in &r.pending {
        human.push_str(&format!(
            "{}  {}  {}（残り {} 秒）\n",
            p.id,
            p.source_label(),
            p.summary,
            p.expires_in_secs
        ));
    }
    if r.pending.is_empty() {
        human.push_str("承認待ちはありません\n");
    }
    let pending: Vec<Value> = r
        .pending
        .iter()
        .map(crate::macro_commands::redact_pending)
        .collect();
    ctx.emit("pending list", json!({"pending": pending}), &human);
    Ok(())
}

trait SourceLabel {
    fn source_label(&self) -> &'static str;
}

impl SourceLabel for atelier_ipc::message::PendingDto {
    fn source_label(&self) -> &'static str {
        match self.source {
            atelier_ipc::message::HistorySource::Agent => "agent",
            atelier_ipc::message::HistorySource::Cli => "cli",
            _ => "other",
        }
    }
}

pub fn history(ctx: &mut Ctx, limit: Option<usize>) -> CmdResult {
    let mut c = ctx.connect()?;
    let mut r: HistoryListResult = call(&mut c, Request::HistoryList)?;
    if let Some(n) = limit {
        let skip = r.entries.len().saturating_sub(n);
        r.entries.drain(..skip);
    }
    let mut human = String::new();
    human.push_str(&format!("現在地: {}（0 は一番古い項目より前）\n", r.cursor));
    for e in &r.entries {
        human.push_str(&format!(
            "{} #{:<3} {}  {:<8} {}\n",
            if e.id == r.cursor { ">" } else { " " },
            e.id,
            e.at,
            format!("{:?}", e.source).to_lowercase(),
            e.summary
        ));
    }
    if r.entries.is_empty() {
        human.push_str("履歴はまだありません\n");
    }
    ctx.emit(
        "history",
        json!({"keyboard_uid": r.keyboard_uid, "cursor": r.cursor, "entries": r.entries}),
        &human,
    );
    Ok(())
}

pub fn log(ctx: &mut Ctx, since: Option<String>, limit: Option<u32>) -> CmdResult {
    let mut c = ctx.connect()?;
    let r: AuditListResult = call(&mut c, Request::AuditList(AuditListParams { limit, since }))?;
    let mut human = String::new();
    for e in &r.entries {
        human.push_str(&format!(
            "{}  {:<6} {:<9} {:<11} {}\n",
            e.at,
            format!("{:?}", e.caller).to_lowercase(),
            format!("{:?}", e.result).to_lowercase(),
            e.command,
            e.summary
        ));
    }
    if r.entries.is_empty() {
        human.push_str("監査ログはまだありません\n");
    }
    ctx.emit("log", json!({"entries": r.entries}), &human);
    Ok(())
}

pub fn guide(ctx: &mut Ctx) -> CmdResult {
    if ctx.json {
        ctx.emit("guide", json!({"markdown": crate::guide::GUIDE}), "");
    } else {
        let _ = write!(ctx.out, "{}", crate::guide::GUIDE);
    }
    Ok(())
}

// ---------------------------------------------------------------------------
// --no-wait と pending status
// ---------------------------------------------------------------------------

/// `--no-wait` を使う前に、デーモンが対応しているかを確かめる。古いデーモンは `no_wait` を無視して
/// 承認まで応答を返さないので、`approval.status` が通ること（知らない ID は `not_found`）で判別する。
pub(crate) fn ensure_no_wait(c: &mut Client) -> Result<(), CliError> {
    let probe = Request::ApprovalStatus(ApprovalIdParams { id: "p0".into() });
    match c.call(&probe, &mut |_| {}) {
        Err(e) if e.code != "NOT_FOUND" => Err(CliError::new(
            "ERROR",
            exit::OTHER,
            format!("--no-wait を使えないので、何も頼んでいません: {}", e.message),
            "デーモンを更新してください",
        )),
        _ => Ok(()),
    }
}

/// `no_wait` の要求が承認待ちに入っていたら、その案内を出して `true`。
pub(crate) fn emit_queued(ctx: &mut Ctx, name: &str, value: &Value, not_yet: &str) -> Result<bool, CliError> {
    if value.get("queued").is_none() {
        return Ok(false);
    }
    let q = to_typed::<QueuedResult>(value.clone())?.queued;
    ctx.emit(
        name,
        json!({
            "queued": true,
            "applied": false,
            "state": "pending",
            "approval_id": q.approval_id,
            "expires_in_secs": q.expires_in_secs,
        }),
        &format!(
            "承認待ちに入れました（ID {id}、期限 {secs} 秒）。{not_yet}。\n結果は `atelier pending status {id}` で確かめてください",
            id = q.approval_id,
            secs = q.expires_in_secs
        ),
    );
    Ok(true)
}

/// `pending status`。見られたら状態を出して、状態に応じた終了コードを返す。
pub fn pending_status(ctx: &mut Ctx, id: String) -> Result<i32, CliError> {
    let mut c = ctx.connect()?;
    let req = Request::ApprovalStatus(ApprovalIdParams { id });
    let r: ApprovalStatusResult = call(&mut c, req).map_err(|mut e| {
        if e.code == "NOT_FOUND" {
            e.hint = "ID を確かめてください。結果はデーモンのメモリに直近 50 件だけで、再起動すると消えます（`atelier log` でも確かめられます）".into();
        }
        e
    })?;
    let (mut human, code) = match r.state {
        ApprovalState::Pending => (
            format!(
                "{}: 承認待ちです（残り {} 秒）。まだ反映していません",
                r.id,
                r.expires_in_secs.unwrap_or(0)
            ),
            exit::OK,
        ),
        ApprovalState::Approved => (format!("{}: 承認されました", r.id), exit::OK),
        ApprovalState::Rejected => (
            format!(
                "{}: 却下されました。勝手にやり直さず、理由をユーザーに確認してください",
                r.id
            ),
            exit::REJECTED,
        ),
        ApprovalState::Expired => (
            format!("{}: 期限が切れました。何も反映していません", r.id),
            exit::TIMEOUT,
        ),
        ApprovalState::Failed => (format!("{}: 失敗しました", r.id), exit::OTHER),
    };
    if let Some(m) = &r.message {
        human.push_str(&format!("\n{m}"));
    }
    ctx.emit("pending status", json!(r), &human);
    Ok(code)
}

// ---------------------------------------------------------------------------
// watch
// ---------------------------------------------------------------------------

/// `watch` に流してよい形にする（上位仕様 G9）。打鍵の中身・マクロの入力テキストは流さない。
///
/// IPC のイベントにそもそも打鍵は無い。マクロの `message` も本来は中身を含まないが、
/// CLI 側でも `id` と成否・失敗コードだけに絞る（二重の柵）。
pub fn watch_line(ev: &Event) -> Option<Value> {
    match ev {
        Event::MacroExecuted(m) => Some(json!({
            "event": "macro.executed",
            "data": {"id": m.id, "ok": m.ok, "error_code": m.error_code},
        })),
        // 承認待ちに付くマクロの中身は流さない
        Event::ApprovalCreated(p) => Some(json!({
            "event": "approval.created",
            "data": crate::macro_commands::redact_pending(p),
        })),
        other => serde_json::to_value(other).ok(),
    }
}

pub fn watch(ctx: &mut Ctx) -> CmdResult {
    let mut c = ctx.connect()?;
    loop {
        let Some(line) = c.read_line()? else {
            return Err(CliError::unreachable("デーモンとの接続が切れました"));
        };
        let Ok(ev) = Event::decode(&line) else { continue };
        if let Some(v) = watch_line(&ev) {
            if writeln!(ctx.out, "{v}").is_err() {
                return Ok(()); // 受け手が閉じた（パイプの先が終わった）
            }
            let _ = ctx.out.flush();
        }
    }
}

// ---------------------------------------------------------------------------
// keymap
// ---------------------------------------------------------------------------

fn read_keymap(c: &mut Client) -> Result<KeymapResult, CliError> {
    call(c, Request::KeymapGet)
}

pub fn keymap_export(ctx: &mut Ctx, output: Option<PathBuf>) -> CmdResult {
    let mut c = ctx.connect()?;
    let km = read_keymap(&mut c)?;
    let text = yaml::export(&km)
        .map_err(|m| CliError::new("ERROR", exit::OTHER, m, "デーモンを更新してください"))?;
    match output {
        Some(path) => {
            std::fs::write(&path, &text).map_err(|e| {
                CliError::usage(
                    "IO_ERROR",
                    format!("{} に書けません: {e}", path.display()),
                    "書き込める場所を指定してください",
                )
            })?;
            ctx.emit(
                "keymap export",
                json!({"path": path.display().to_string(), "revision": km.revision, "layers": km.layers}),
                &format!(
                    "{} に書き出しました（revision {}）",
                    path.display(),
                    km.revision.as_deref().unwrap_or("")
                ),
            );
        }
        None if ctx.json => {
            let doc = yaml::parse(&text).ok();
            let layers: Vec<Value> = doc
                .map(|d| {
                    d.layers
                        .iter()
                        .map(|l| {
                            let keys: serde_json::Map<String, Value> = l
                                .keys
                                .iter()
                                .map(|(k, v)| {
                                    let name = match v {
                                        yaml::Cell::Text(t) => t.clone(),
                                        yaml::Cell::Number(n) => format!("0x{n:04X}"),
                                    };
                                    (k.clone(), json!(name))
                                })
                                .collect();
                            json!({"index": l.index, "keys": keys})
                        })
                        .collect()
                })
                .unwrap_or_default();
            ctx.emit(
                "keymap export",
                json!({"revision": km.revision, "layers": layers, "yaml": text}),
                "",
            );
        }
        None => {
            let _ = write!(ctx.out, "{text}");
        }
    }
    Ok(())
}

/// YAML ファイルを読んで、実機との差分を求める。
fn load_changes(
    ctx: &mut Ctx,
    c: &mut Client,
    file: &PathBuf,
) -> Result<(KeymapResult, Vec<ApplyChange>, Option<String>), CliError> {
    let text = std::fs::read_to_string(file).map_err(|e| {
        CliError::usage(
            "IO_ERROR",
            format!("{} を読めません: {e}", file.display()),
            "ファイルのパスを確かめてください（`atelier keymap export -o km.yaml` で作れます）",
        )
    })?;
    let doc = yaml::parse(&text)
        .map_err(|m| CliError::usage("INVALID_YAML", m, "YAML の書式を確かめてください"))?;
    if doc.revision.is_none() {
        if ctx.caller.is_agentic() {
            return Err(CliError::usage(
                "INVALID_YAML",
                "revision がありません。export した時点のキーマップとの衝突を検出できないので、非対話では書けません",
                "`atelier keymap export` で書き出した YAML の revision 行を消さずに編集してください",
            ));
        }
        ctx.note("警告: revision が無いので、export 後に実機が変わっていても検出できません");
    }
    let km = read_keymap(c)?;
    let changes = yaml::plan_changes(&doc, &km).map_err(|m| {
        CliError::usage(
            "INVALID_YAML",
            m,
            "`atelier keymap export` に出ている座標とキー名だけを使ってください",
        )
    })?;
    Ok((km, changes, doc.revision))
}

fn describe_changes(km: &KeymapResult, changes: &[atelier_ipc::message::SetKeyResult]) -> String {
    let v = yaml::version_of(km);
    changes
        .iter()
        .map(|c| {
            format!(
                "  {}\n",
                yaml::describe(v, c.layer, c.row, c.col, c.before, c.after)
            )
        })
        .collect()
}

fn print_findings(ctx: &mut Ctx, findings: &[FindingDto]) {
    for f in findings {
        ctx.note(&format!(
            "  {} {}: {}",
            f.guard,
            if f.blocking { "拒否" } else { "警告" },
            f.message
        ));
    }
}

pub fn keymap_diff(ctx: &mut Ctx, file: PathBuf) -> CmdResult {
    let mut c = ctx.connect()?;
    let (km, changes, revision) = load_changes(ctx, &mut c, &file)?;
    if changes.is_empty() {
        ctx.emit(
            "keymap diff",
            json!({"changed_count": 0, "changes": [], "blocked": false}),
            "差分はありません（YAML は実機と同じです）",
        );
        return Ok(());
    }
    let params = ApplyParams {
        changes,
        dry_run: Some(true),
        base_revision: revision,
        command: Some(format!("keymap diff {}", file.display())),
        ..Default::default()
    };
    let r: ApplyResult = call(&mut c, Request::KeymapApply(params))?;
    let guard = r.guard.clone();
    let names = changes_json(&km, &r.changes);
    if let Some(g) = guard.as_ref().filter(|g| g.blocked) {
        return Err(CliError::new(
            "GUARDRAIL_BLOCKED",
            exit::GUARDRAIL,
            "安全装置に止められる変更です（書き込みはしていません）",
            "details.findings の message に従って案を直し、もう一度 `atelier keymap diff` を実行してください",
        )
        .with_details(
            json!({"findings": findings_json(g), "changes": names, "changed_count": g.changed_count}),
        ));
    }
    let mut human = format!(
        "{} キーが変わります:\n{}",
        r.changes.len(),
        describe_changes(&km, &r.changes)
    );
    if let Some(g) = &guard {
        human.push_str(&format!(
            "上限 {} キー（今回 {}）。{}\n",
            g.max_changes,
            g.changed_count,
            if g.approval_required {
                "apply はデスクトップでの承認を待ちます"
            } else {
                "apply は端末で確認してから書きます"
            }
        ));
    }
    ctx.emit(
        "keymap diff",
        json!({
            "changed_count": r.changes.len(),
            "changes": names,
            "blocked": false,
            "findings": guard.as_ref().map(findings_json),
            "approval_required": guard.as_ref().map(|g| g.approval_required),
        }),
        &human,
    );
    if let Some(g) = &guard {
        print_findings(ctx, &g.findings);
    }
    Ok(())
}

fn changes_json(km: &KeymapResult, changes: &[atelier_ipc::message::SetKeyResult]) -> Value {
    let v = yaml::version_of(km);
    Value::Array(
        changes
            .iter()
            .map(|c| {
                json!({
                    "layer": c.layer,
                    "position": yaml::position_name(c.row, c.col),
                    "row": c.row,
                    "col": c.col,
                    "before": format_keycode(v, c.before),
                    "after": format_keycode(v, c.after),
                })
            })
            .collect(),
    )
}

/// y/N を聞く。`--yes` なら聞かない。非対話では呼ばない。
fn confirm(ctx: &mut Ctx, question: &str, yes: bool) -> Result<(), CliError> {
    if yes {
        return Ok(());
    }
    let _ = write!(ctx.err, "{question} [y/N] ");
    let _ = ctx.err.flush();
    let mut line = String::new();
    let _ = ctx.input.read_line(&mut line);
    if matches!(line.trim().to_ascii_lowercase().as_str(), "y" | "yes") {
        Ok(())
    } else {
        Err(CliError::new(
            "ABORTED",
            exit::OTHER,
            "中止しました。何も書いていません",
            "",
        ))
    }
}

/// `keymap apply` / `keymap set` の書き込みの指定。
struct WriteArgs {
    changes: Vec<ApplyChange>,
    revision: Option<String>,
    command: String,
    yes: bool,
    timeout: Option<u32>,
    no_wait: bool,
    /// 試し打ちの秒数。
    trial: Option<u32>,
    name: &'static str,
}

/// `keymap apply` / `keymap set` の共通部分。
fn write_changes(ctx: &mut Ctx, c: &mut Client, km: &KeymapResult, args: WriteArgs) -> CmdResult {
    let WriteArgs {
        changes,
        revision,
        command,
        yes,
        timeout,
        no_wait,
        trial,
        name,
    } = args;
    if changes.is_empty() {
        ctx.emit(
            name,
            json!({"changed_count": 0, "written": 0}),
            "差分はありません（何も書いていません）",
        );
        return Ok(());
    }
    // 古いデーモンは `trial_secs` を無視して普通に書いてしまうので、先に対応しているか確かめる
    if trial.is_some() {
        call::<TrialGetResult>(c, Request::TrialGet).map_err(|e| {
            CliError::new(
                "ERROR",
                exit::OTHER,
                format!("試し打ちを使えないので、何も書いていません: {}", e.message),
                "デーモンを更新してください",
            )
        })?;
    }
    let agentic = ctx.caller.is_agentic();
    if agentic && yes {
        ctx.note("注意: 非対話の呼び出しなので --yes は無視します（デスクトップでの承認が要ります）");
    }
    if !agentic && !yes {
        // 端末の人には、書く前に差分と警告を見せて y/N を聞く
        let preview = ApplyParams {
            changes: changes.clone(),
            dry_run: Some(true),
            base_revision: revision.clone(),
            command: Some(command.clone()),
            ..Default::default()
        };
        let r: ApplyResult = call(c, Request::KeymapApply(preview))?;
        let _ = write!(
            ctx.err,
            "{} キーを書き込みます:\n{}",
            r.changes.len(),
            describe_changes(km, &r.changes)
        );
        if let Some(g) = &r.guard {
            print_findings(ctx, &g.findings);
            if g.blocked {
                return Err(CliError::new(
                    "GUARDRAIL_BLOCKED",
                    exit::GUARDRAIL,
                    "書けないキーコードが含まれています（何も書いていません）",
                    "別のキーコードにしてください",
                )
                .with_details(json!({"findings": findings_json(g)})));
            }
        }
        if let Some(secs) = trial {
            ctx.note(&format!("{secs} 秒の試し打ちです"));
        }
        confirm(ctx, "書き込みますか？", false)?;
    }
    let wait = timeout.unwrap_or(120);
    // 対話的な CLI は承認が要らないので、`--no-wait` があってもその場で書く
    let no_wait = no_wait && agentic;
    if no_wait {
        ensure_no_wait(c)?;
    } else if agentic {
        ctx.note(&format!(
            "デスクトップでの承認を待っています（最大 {wait} 秒）。Atelier の画面か通知から承認してください"
        ));
    }
    let params = ApplyParams {
        changes,
        base_revision: revision,
        command: Some(command),
        wait_secs: agentic.then_some(wait),
        trial_secs: trial,
        no_wait,
        ..Default::default()
    };
    let mut notes: Vec<String> = Vec::new();
    let value = c.call(&Request::KeymapApply(params), &mut |ev| {
        // `--no-wait` は ID を結果として出すので、案内は重ねない
        if let Event::ApprovalCreated(p) = ev
            && !no_wait
        {
            notes.push(format!("承認待ち ID: {}（{}）", p.id, p.summary));
        }
    })?;
    for n in &notes {
        ctx.note(n);
    }
    if emit_queued(ctx, name, &value, "まだ書いていません")? {
        return Ok(());
    }
    let r: ApplyResult = to_typed(value)?;
    let written = r.changes.iter().filter(|c| c.written).count();
    let written_changes: Vec<_> = r.changes.iter().filter(|c| c.written).copied().collect();
    let mut human = format!(
        "{written} キーを書き込みました\n{}",
        describe_changes(km, &written_changes)
    );
    if let Some(id) = r.history_id {
        human.push_str(&format!("履歴 #{id}（`atelier undo` で戻せます）\n"));
    }
    if let Some(t) = &r.trial {
        human.push_str(&format!("{}\n", describe_trial(t)));
    }
    let mut payload = json!({
        "changed_count": r.changes.len(),
        "written": written,
        "changes": changes_json(km, &written_changes),
        "approval_id": r.approval_id,
        "history_id": r.history_id,
        "findings": r.guard.as_ref().map(findings_json),
    });
    if let Some(t) = &r.trial {
        payload["trial"] = json!(t);
    }
    ctx.emit(name, payload, &human);
    if let Some(g) = &r.guard {
        print_findings(ctx, &g.findings);
    }
    Ok(())
}

pub fn keymap_apply(
    ctx: &mut Ctx,
    file: PathBuf,
    yes: bool,
    timeout: Option<u32>,
    no_wait: bool,
    trial: Option<u32>,
) -> CmdResult {
    let mut c = ctx.connect()?;
    let (km, changes, revision) = load_changes(ctx, &mut c, &file)?;
    let command = format!("keymap apply {}", file.display());
    let args = WriteArgs {
        changes,
        revision,
        command,
        yes,
        timeout,
        no_wait,
        trial,
        name: "keymap apply",
    };
    write_changes(ctx, &mut c, &km, args)
}

pub fn keymap_set(
    ctx: &mut Ctx,
    layer: u8,
    pos: String,
    keycode: String,
    yes: bool,
    timeout: Option<u32>,
    no_wait: bool,
) -> CmdResult {
    let (row, col) = pos
        .split_once(',')
        .and_then(|(r, c)| Some((r.trim().parse::<u8>().ok()?, c.trim().parse::<u8>().ok()?)))
        .ok_or_else(|| {
            CliError::usage(
                "INVALID_ARGS",
                format!("位置 `{pos}` を読めません"),
                "`<row>,<col>` の形で書きます（例: `atelier keymap set 0 3,1 KC_LCTL`）",
            )
        })?;
    let mut c = ctx.connect()?;
    let km = read_keymap(&mut c)?;
    let version: KeycodeVersion = yaml::version_of(&km);
    let new = parse_keycode(version, &keycode)
        .map_err(|m| CliError::usage("INVALID_ARGS", m, "`atelier guide` と `atelier keymap export` に出ているキー名を使ってください（16 進でも書けます）"))?;
    if layer >= km.layers || !km.layout.keys.iter().any(|k| k.row == row && k.col == col) {
        return Err(CliError::usage(
            "INVALID_ARGS",
            format!(
                "レイヤー {layer} の {} は配列図にありません",
                yaml::position_name(row, col)
            ),
            "`atelier keymap export` に出ている座標だけ使えます",
        ));
    }
    let current = km.keymap[layer as usize][row as usize][col as usize];
    let changes = if current == new {
        Vec::new()
    } else {
        vec![ApplyChange {
            layer,
            row,
            col,
            keycode: new,
            expected: current,
        }]
    };
    let command = format!("keymap set {layer} {row},{col} {keycode}");
    let args = WriteArgs {
        changes,
        revision: None,
        command,
        yes,
        timeout,
        no_wait,
        trial: None,
        name: "keymap set",
    };
    write_changes(ctx, &mut c, &km, args)
}

// ---------------------------------------------------------------------------
// undo / redo
// ---------------------------------------------------------------------------

pub fn undo_redo(ctx: &mut Ctx, redo: bool, yes: bool, timeout: Option<u32>, no_wait: bool) -> CmdResult {
    let name = if redo { "redo" } else { "undo" };
    let mut c = ctx.connect()?;
    let agentic = ctx.caller.is_agentic();
    if agentic && yes {
        ctx.note("注意: 非対話の呼び出しなので --yes は無視します");
    }
    if !agentic && !yes {
        // 何が戻る / 進むかを見せる（GUI 向けの要求は書かずに行き先だけ返す）
        let preview: HistoryMoveResult = call(
            &mut c,
            if redo {
                Request::HistoryRedo
            } else {
                Request::HistoryUndo
            },
        )?;
        let summary = preview
            .entry
            .as_ref()
            .map_or(String::new(), |e| format!("#{} {}", e.id, e.summary));
        let _ = writeln!(ctx.err, "{}: {summary}", if redo { "やり直す" } else { "戻す" });
        confirm(
            ctx,
            if redo {
                "やり直しますか？"
            } else {
                "戻しますか？"
            },
            false,
        )?;
    }
    let wait = timeout.unwrap_or(120);
    let params = CommandParams {
        command: Some(name.to_owned()),
        wait_secs: (agentic && redo).then_some(wait),
        no_wait: no_wait && agentic && redo,
    };
    if params.no_wait {
        ensure_no_wait(&mut c)?;
    } else if agentic && redo {
        ctx.note(&format!("デスクトップでの承認を待っています（最大 {wait} 秒）"));
    }
    let req = if redo {
        Request::HistoryRedoNow(params)
    } else {
        Request::HistoryUndoNow(params)
    };
    let value = c.call(&req, &mut |_| {})?;
    if emit_queued(ctx, name, &value, "まだ書いていません")? {
        return Ok(());
    }
    let r: HistoryWriteResult = to_typed(value)?;
    let written = r.changes.iter().filter(|c| c.written).count();
    ctx.emit(
        name,
        json!({"cursor": r.cursor, "written": written, "approval_id": r.approval_id}),
        &format!(
            "{}ました（{written} キー。履歴の現在地 {}）",
            if redo { "やり直し" } else { "戻し" },
            r.cursor
        ),
    );
    Ok(())
}
