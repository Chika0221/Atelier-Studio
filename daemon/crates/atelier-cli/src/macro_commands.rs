//! `atelier macro …`。保存・削除は必ずデスクトップの承認を待つ（対話的でも。`--yes` でも飛ばせない）。
//! 承認するかはデーモンが決める。ここは要求を出して待つだけ。

use std::path::PathBuf;

use atelier_ipc::message::{
    ApprovalStatus, Event, IdParams, MacroApplyResult, MacroGetResult, MacroListResult, MacroPlanParams,
    MacroPlanResult, MacroRequestApplyParams, MacroRequestTestParams, MacroSummary, MacroTestResult,
    PendingDto, Request,
};
use serde_json::{Value, json};

use crate::client::Client;
use crate::commands::{CmdResult, Ctx, call, emit_queued, ensure_no_wait, to_typed};
use crate::error::{CliError, exit};
use crate::macro_yaml;

const DEFAULT_WAIT: u32 = 120;

/// 承認待ちを外に出す形。マクロの中身（コマンド・入力テキスト）は `kind` / `id` / `name` に絞る。
pub fn redact_pending(p: &PendingDto) -> Value {
    let mut v = serde_json::to_value(p).unwrap_or(Value::Null);
    if let Some(m) = &p.macro_review {
        v["macro"] = json!({"kind": m.kind, "id": m.id, "name": m.name});
    }
    v
}

/// デーモンのエラーのヒントを、マクロ向けに直す（共通のヒントはキーマップ向けのため）。
fn hinted(mut e: CliError) -> CliError {
    let hint = match e.code {
        "CONFLICT" => "マクロが変わっています。`atelier macro export` からやり直してください",
        "NOT_FOUND" => "`atelier macro list` で ID を確かめてください",
        _ => return e,
    };
    e.hint = hint.into();
    e
}

fn request<T: serde::de::DeserializeOwned>(c: &mut Client, req: Request) -> Result<T, CliError> {
    call(c, req).map_err(hinted)
}

fn yaml_error(m: String) -> CliError {
    CliError::usage("INVALID_YAML", m, "`atelier macro export` の形に合わせてください")
}

fn not_found(id: &str) -> CliError {
    CliError::new(
        "NOT_FOUND",
        exit::OTHER,
        format!("マクロ {id} がありません"),
        "`atelier macro list` で ID を確かめてください",
    )
}

fn find(c: &mut Client, id: &str) -> Result<Option<MacroSummary>, CliError> {
    let r: MacroListResult = request(c, Request::MacroList)?;
    Ok(r.macros.into_iter().find(|m| m.id == id))
}

fn status_name(s: ApprovalStatus) -> &'static str {
    match s {
        ApprovalStatus::Approved => "approved",
        ApprovalStatus::Unapproved => "unapproved",
        ApprovalStatus::Modified => "modified",
        ApprovalStatus::Invalid => "invalid",
        ApprovalStatus::Removed => "removed",
    }
}

pub fn list(ctx: &mut Ctx) -> CmdResult {
    let mut c = ctx.connect()?;
    let r: MacroListResult = request(&mut c, Request::MacroList)?;
    let mut human = String::new();
    for m in &r.macros {
        human.push_str(&format!(
            "{:<20} {:<10} {:>3} アクション  {}\n",
            m.id,
            status_name(m.status),
            m.action_count,
            m.name
        ));
    }
    if r.macros.is_empty() {
        human.push_str("マクロはまだありません\n");
    }
    ctx.emit("macro list", json!({"macros": r.macros}), &human);
    Ok(())
}

fn get(c: &mut Client, id: &str) -> Result<MacroGetResult, CliError> {
    request(c, Request::MacroGet(IdParams { id: id.to_owned() }))
}

pub fn show(ctx: &mut Ctx, id: String) -> CmdResult {
    let mut c = ctx.connect()?;
    let r = get(&mut c, &id)?;
    let yaml = macro_yaml::render(&r.definition, None).map_err(yaml_error)?;
    let human = format!(
        "状態: {}\nrevision: {}\n\n{yaml}",
        status_name(r.status),
        r.revision
    );
    ctx.emit(
        "macro show",
        json!({"macro": r.definition, "revision": r.revision, "status": r.status}),
        &human,
    );
    Ok(())
}

pub fn export(ctx: &mut Ctx, id: String, output: Option<PathBuf>) -> CmdResult {
    let mut c = ctx.connect()?;
    let r = get(&mut c, &id)?;
    let text = format!(
        "# atelier macro export の出力。revision の行は消さないでください（apply の衝突の検出に使います）。\n{}",
        macro_yaml::render(&r.definition, Some(&r.revision)).map_err(yaml_error)?
    );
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
                "macro export",
                json!({"path": path.display().to_string(), "id": id, "revision": r.revision}),
                &format!("{} に書き出しました", path.display()),
            );
        }
        None if ctx.json => ctx.emit(
            "macro export",
            json!({"id": id, "revision": r.revision, "macro": r.definition, "yaml": text}),
            "",
        ),
        None => {
            let _ = write!(ctx.out, "{text}");
        }
    }
    Ok(())
}

/// YAML を読んで、デーモンに計画させる（何も書かない）。今の状態（新規は `None`）も返す。
fn plan_file(
    ctx: &mut Ctx,
    c: &mut Client,
    file: &PathBuf,
) -> Result<(MacroPlanResult, Option<MacroSummary>), CliError> {
    let text = std::fs::read_to_string(file).map_err(|e| {
        CliError::usage(
            "IO_ERROR",
            format!("{} を読めません: {e}", file.display()),
            "ファイルのパスを確かめてください",
        )
    })?;
    let doc = macro_yaml::parse(&text).map_err(yaml_error)?;
    let id = doc.definition.id.clone();
    let current = find(c, &id)?;
    let definition = doc.definition;
    let params = match (&current, doc.revision) {
        (Some(_), Some(base_revision)) => MacroPlanParams::Update {
            definition,
            base_revision,
        },
        (Some(_), None) if ctx.caller.is_agentic() => {
            return Err(CliError::usage(
                "INVALID_YAML",
                format!("マクロ {id} は既にあるのに revision がありません"),
                "更新するなら `atelier macro export` の YAML を編集してください。新しく作るなら別の id にしてください",
            ));
        }
        (Some(m), None) => {
            ctx.note("警告: revision が無いので、export 後にマクロが変わっていても検出できません");
            MacroPlanParams::Update {
                definition,
                base_revision: m.revision.clone(),
            }
        }
        (None, Some(_)) => {
            return Err(CliError::new(
                "CONFLICT",
                exit::CONFLICT,
                format!("マクロ {id} は export した後に削除されています"),
                "新しく作り直すなら revision の行を消してください",
            ));
        }
        (None, None) => MacroPlanParams::Create { definition },
    };
    let plan = request(c, Request::MacroPlan(params))?;
    Ok((plan, current))
}

/// 計画の前後を YAML にした差分。
fn diff_of(plan: &MacroPlanResult) -> Vec<String> {
    let yaml = |t: &Option<String>| t.as_deref().map(macro_yaml::from_file).unwrap_or_default();
    macro_yaml::line_diff(&yaml(&plan.before), &yaml(&plan.after))
}

/// 書いても何も変わらないか（内容が同じで、承認済み）。未承認のままなら、同じ内容でも承認を頼む意味がある。
fn unchanged(plan: &MacroPlanResult, current: &Option<MacroSummary>) -> bool {
    plan.before == plan.after
        && current
            .as_ref()
            .is_some_and(|m| m.status == ApprovalStatus::Approved)
}

pub fn diff(ctx: &mut Ctx, file: PathBuf) -> CmdResult {
    let mut c = ctx.connect()?;
    let (plan, current) = plan_file(ctx, &mut c, &file)?;
    let changed = !unchanged(&plan, &current);
    let lines = if changed { diff_of(&plan) } else { Vec::new() };
    let human = if changed {
        format!(
            "マクロ {} の{}:\n{}\napply はデスクトップでの承認を待ちます",
            plan.id,
            if current.is_some() {
                "更新"
            } else {
                "新規作成"
            },
            lines.join("\n")
        )
    } else {
        "差分はありません".into()
    };
    ctx.emit(
        "macro diff",
        json!({
            "id": plan.id,
            "op": plan.op,
            "changed": changed,
            "diff": lines,
            "approval_required": changed,
        }),
        &human,
    );
    Ok(())
}

/// 承認を頼んで待つ前の案内。
fn announce_wait(ctx: &mut Ctx, wait: u32, yes: bool, no_wait: bool) {
    if yes {
        ctx.note("注意: --yes では承認を飛ばせません（デスクトップでの承認が要ります）");
    }
    if no_wait {
        return;
    }
    ctx.note(&format!(
        "デスクトップでの承認を待っています（最大 {wait} 秒）。Atelier の画面か通知から承認してください"
    ));
}

/// 承認待ちに入る要求を送って、結末まで待つ。`no_wait` なら返るのは承認待ちの ID（[`emit_queued`]）。
fn wait_for_approval(ctx: &mut Ctx, c: &mut Client, req: Request, no_wait: bool) -> Result<Value, CliError> {
    let mut notes = Vec::new();
    let value = c.call(&req, &mut |ev| {
        if let Event::ApprovalCreated(p) = ev
            && p.macro_review.is_some()
            && !no_wait
        {
            notes.push(format!("承認待ち ID: {}（{}）", p.id, p.summary));
        }
    });
    for n in &notes {
        ctx.note(n);
    }
    value.map_err(hinted)
}

/// 計画を承認待ちに入れ、書けたら結果を出す。
fn submit(
    ctx: &mut Ctx,
    c: &mut Client,
    name: &'static str,
    plan: MacroPlanResult,
    yes: bool,
    timeout: Option<u32>,
    no_wait: bool,
) -> CmdResult {
    let wait = timeout.unwrap_or(DEFAULT_WAIT);
    if no_wait {
        ensure_no_wait(c)?;
    }
    let _ = writeln!(ctx.err, "{}", diff_of(&plan).join("\n"));
    announce_wait(ctx, wait, yes, no_wait);
    let req = Request::MacroRequestApply(MacroRequestApplyParams {
        plan_id: plan.plan_id,
        wait_secs: Some(wait),
        no_wait,
    });
    let value = wait_for_approval(ctx, c, req, no_wait)?;
    let not_yet = if name == "macro delete" {
        "まだ削除していません"
    } else {
        "まだ保存していません"
    };
    if emit_queued(ctx, name, &value, not_yet)? {
        return Ok(());
    }
    let r: MacroApplyResult = to_typed(value)?;
    let verb = if r.revision.is_some() { "保存" } else { "削除" };
    ctx.emit(
        name,
        json!({"id": r.id, "op": r.op, "revision": r.revision, "changed": true}),
        &format!("マクロ {} を{verb}しました", r.id),
    );
    Ok(())
}

pub fn apply(ctx: &mut Ctx, file: PathBuf, yes: bool, timeout: Option<u32>, no_wait: bool) -> CmdResult {
    let mut c = ctx.connect()?;
    let (plan, current) = plan_file(ctx, &mut c, &file)?;
    if unchanged(&plan, &current) {
        ctx.emit(
            "macro apply",
            json!({"id": plan.id, "changed": false}),
            "差分はありません（何もしていません）",
        );
        return Ok(());
    }
    submit(ctx, &mut c, "macro apply", plan, yes, timeout, no_wait)
}

pub fn delete(ctx: &mut Ctx, id: String, yes: bool, timeout: Option<u32>, no_wait: bool) -> CmdResult {
    let mut c = ctx.connect()?;
    let current = find(&mut c, &id)?.ok_or_else(|| not_found(&id))?;
    let plan = request(
        &mut c,
        Request::MacroPlan(MacroPlanParams::Delete {
            id,
            base_revision: current.revision,
        }),
    )?;
    submit(ctx, &mut c, "macro delete", plan, yes, timeout, no_wait)
}

pub fn test(ctx: &mut Ctx, id: String, yes: bool, timeout: Option<u32>, no_wait: bool) -> CmdResult {
    let mut c = ctx.connect()?;
    let r: MacroTestResult = if ctx.caller.is_agentic() {
        let wait = timeout.unwrap_or(DEFAULT_WAIT);
        if no_wait {
            ensure_no_wait(&mut c)?;
        }
        announce_wait(ctx, wait, yes, no_wait);
        let req = Request::MacroRequestTest(MacroRequestTestParams {
            id,
            wait_secs: Some(wait),
            no_wait,
        });
        let value = wait_for_approval(ctx, &mut c, req, no_wait)?;
        if emit_queued(ctx, "macro test", &value, "まだ実行していません")? {
            return Ok(());
        }
        to_typed(value)?
    } else {
        request(&mut c, Request::MacroTest(IdParams { id }))?
    };
    ctx.emit(
        "macro test",
        json!({"id": r.id, "duration_ms": r.duration_ms}),
        &format!("マクロ {} を実行しました（{} ms）", r.id, r.duration_ms),
    );
    Ok(())
}
