//! マクロ・ユーザー定義アクションのインポート・エクスポート（ipc.md §4.28〜§4.30）。
//!
//! `.atpack`（JSON 1 ファイル）の読み書きは GUI がする。ここは中身の JSON を作る・検証する・
//! `<config>` に書くだけで、**ファイルパスは受け取らない**（任意のパスを読み書きさせないため）。
//!
//! - 書き出し: 保存済みのファイルから作る。マクロは `call_macro` の呼び先と、`custom` で呼ぶアクションも一緒に入れる。
//!   承認記録は入れない
//! - 取り込み: まず検証（不正なら何も書かない）→ 一時ディレクトリに全部用意 → 差し替え。
//!   途中で失敗したら戻す。取り込んだものは**すべて未承認**（承認記録は消す）

use std::collections::{BTreeSet, HashMap};
use std::io::Write;
use std::path::Path;

use atelier_core::macros::{
    ActionDef, CallError, Macro, check_custom_params, is_safe_relative_path, is_valid_id, parse_action_file,
    parse_macro, parse_macro_file, resolve_calls,
};
use atelier_ipc::message::{
    ActionChanged, ApprovalStatus, BundleExportParams, BundleExportResult, BundleImportParams,
    BundleImportResult, BundleInspectResult, BundleKind, ConflictResolution, ErrorBody, ErrorCode, Event,
    ImportOutcome, ImportedItem, MacroActionDto, MacroChangeKind, MacroChanged, MacroDto, PackAction,
    PackActionInfo, PackDto, PackFile, PackFileInfo, PackMacroInfo,
};
use serde_json::Value;

use super::store::{ACTION_FILE, Approvals, Store, sha256_hex};
use super::{MacroService, err, inspect_action, io_err, load_macro, render_macro_file};

/// `.atpack` の形式のバージョン。
pub const PACK_FORMAT: u64 = 1;
/// `.atpack` 全体（JSON にしたときのバイト数）の上限。16 MiB のファイルが base64 で 4/3 倍になっても入る大きさ。
pub const MAX_PACK_BYTES: usize = 32 * 1024 * 1024;
/// アクション1個のファイル数の上限（`store.rs` の `MAX_ACTION_FILES` と同じ）。
const MAX_FILES: usize = 256;
/// アクション1個の中身の合計の上限（`store.rs` の `MAX_ACTION_BYTES` と同じ）。
const MAX_ACTION_BYTES: usize = 16 * 1024 * 1024;
/// 1 つの `.atpack` に入るマクロ・アクションの数の上限。
const MAX_ITEMS: usize = 100;
/// パスの1区切りの長さの上限（ファイルシステムの 255 バイトに余裕を見る）。
const MAX_SEGMENT_BYTES: usize = 200;

// ---------------------------------------------------------------------------
// base64（標準のアルファベット・`=` 詰め。新しい依存を足さずに済ませる）
// ---------------------------------------------------------------------------

const B64: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

pub fn base64_encode(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(bytes.len().div_ceil(3) * 4);
    for chunk in bytes.chunks(3) {
        let n = (u32::from(chunk[0]) << 16)
            | (u32::from(*chunk.get(1).unwrap_or(&0)) << 8)
            | u32::from(*chunk.get(2).unwrap_or(&0));
        out.push(B64[(n >> 18) as usize & 63] as char);
        out.push(B64[(n >> 12) as usize & 63] as char);
        out.push(if chunk.len() > 1 {
            B64[(n >> 6) as usize & 63] as char
        } else {
            '='
        });
        out.push(if chunk.len() > 2 {
            B64[n as usize & 63] as char
        } else {
            '='
        });
    }
    out
}

pub fn base64_decode(s: &str) -> Result<Vec<u8>, String> {
    let b = s.as_bytes();
    if !b.len().is_multiple_of(4) {
        return Err("base64 の長さが 4 の倍数ではありません".into());
    }
    let val = |c: u8| -> Option<u32> {
        match c {
            b'A'..=b'Z' => Some(u32::from(c - b'A')),
            b'a'..=b'z' => Some(u32::from(c - b'a') + 26),
            b'0'..=b'9' => Some(u32::from(c - b'0') + 52),
            b'+' => Some(62),
            b'/' => Some(63),
            _ => None,
        }
    };
    let mut out = Vec::with_capacity(b.len() / 4 * 3);
    let groups = b.len() / 4;
    for (gi, g) in b.chunks(4).enumerate() {
        let pad = g.iter().rev().take_while(|&&c| c == b'=').count();
        if pad > 2 || (pad > 0 && gi + 1 != groups) {
            return Err("base64 の `=` の位置が不正です".into());
        }
        let mut n = 0u32;
        for (i, &c) in g.iter().enumerate() {
            let v = if i >= 4 - pad {
                0
            } else {
                val(c).ok_or("base64 に使えない文字があります")?
            };
            n = (n << 6) | v;
        }
        out.push((n >> 16) as u8);
        if pad < 2 {
            out.push((n >> 8) as u8);
        }
        if pad < 1 {
            out.push(n as u8);
        }
    }
    Ok(out)
}

// ---------------------------------------------------------------------------
// `.atpack` の検証
// ---------------------------------------------------------------------------

struct PackedAction {
    id: String,
    def: ActionDef,
    files: Vec<(String, Vec<u8>)>,
}

struct PackedMacro {
    mac: Macro,
    dto: MacroDto,
}

struct ParsedPack {
    macros: Vec<PackedMacro>,
    actions: Vec<PackedAction>,
}

fn bad(msg: impl Into<String>) -> ErrorBody {
    err(ErrorCode::InvalidParams, msg)
}

/// `.atpack` の中身を検証して読む。不正ならどこが悪いかを `invalid_params` で返す。
fn parse_pack(v: &Value) -> Result<ParsedPack, ErrorBody> {
    let size = serde_json::to_vec(v).map(|b| b.len()).unwrap_or(usize::MAX);
    if size > MAX_PACK_BYTES {
        return Err(bad(format!(
            ".atpack が大きすぎます（{} MiB まで）",
            MAX_PACK_BYTES / 1024 / 1024
        )));
    }
    let o = v
        .as_object()
        .ok_or_else(|| bad("pack: オブジェクトではありません"))?;
    match o.get("format").and_then(Value::as_u64) {
        Some(PACK_FORMAT) => {}
        Some(n) => return Err(bad(format!("format: 知らない形式のバージョンです: {n}"))),
        None => return Err(bad("format: ありません")),
    }
    let list = |key: &str| -> Result<&[Value], ErrorBody> {
        match o.get(key) {
            None | Some(Value::Null) => Ok(&[]),
            Some(Value::Array(a)) => Ok(a),
            Some(_) => Err(bad(format!("{key}: 配列ではありません"))),
        }
    };
    let macro_vals = list("macros")?;
    let action_vals = list("actions")?;
    if macro_vals.is_empty() && action_vals.is_empty() {
        return Err(bad("マクロもアクションも入っていません"));
    }
    if macro_vals.len() > MAX_ITEMS || action_vals.len() > MAX_ITEMS {
        return Err(bad(format!("マクロ・アクションは {MAX_ITEMS} 個までです")));
    }

    let mut actions: Vec<PackedAction> = Vec::new();
    for (i, a) in action_vals.iter().enumerate() {
        let packed = parse_pack_action(a, &format!("actions[{i}]"))?;
        if actions.iter().any(|x| x.id == packed.id) {
            return Err(bad(format!(
                "actions[{i}].id: 同じ ID のアクションが2つあります: {}",
                packed.id
            )));
        }
        actions.push(packed);
    }

    let mut macros: Vec<PackedMacro> = Vec::new();
    for (i, m) in macro_vals.iter().enumerate() {
        let at = format!("macros[{i}]");
        let mac = parse_macro(m).map_err(|e| bad(format!("{at}: {e}")))?;
        let dto: MacroDto = serde_json::from_value(m.clone()).map_err(|e| bad(format!("{at}: {e}")))?;
        if macros.iter().any(|x| x.mac.id == mac.id) {
            return Err(bad(format!("{at}.id: 同じ ID のマクロが2つあります: {}", mac.id)));
        }
        // .atpack だけで完結していること（別 PC で呼び先が無い状態を作らない）
        for (ai, act) in mac.actions.iter().enumerate() {
            if let atelier_core::macros::Action::Custom { action, params } = act {
                let packed = actions.iter().find(|x| x.id == *action).ok_or_else(|| {
                    bad(format!(
                        "{at}.actions[{ai}]: 呼んでいるアクション {action} が .atpack に入っていません"
                    ))
                })?;
                check_custom_params(&packed.def, params, &format!("{at}.actions[{ai}]")).map_err(bad)?;
            }
        }
        macros.push(PackedMacro { mac, dto });
    }
    // 呼び先のマクロも .atpack だけで完結し、循環が無いこと
    for (i, m) in macros.iter().enumerate() {
        resolve_calls(&m.mac, |id| {
            macros
                .iter()
                .find(|x| x.mac.id == id)
                .map(|x| x.mac.clone())
                .ok_or_else(|| format!("呼んでいるマクロ {id} が .atpack に入っていません"))
        })
        .map_err(|e| bad(format!("macros[{i}]: {}", call_message(e))))?;
    }
    Ok(ParsedPack { macros, actions })
}

fn call_message(e: CallError<String>) -> String {
    let message = e.graph_message();
    match e {
        CallError::Lookup(m) => m,
        _ => message.unwrap_or_default(),
    }
}

fn parse_pack_action(v: &Value, at: &str) -> Result<PackedAction, ErrorBody> {
    let o = v
        .as_object()
        .ok_or_else(|| bad(format!("{at}: オブジェクトではありません")))?;
    let id = o
        .get("id")
        .and_then(Value::as_str)
        .ok_or_else(|| bad(format!("{at}.id: 文字列がありません")))?
        .to_owned();
    if !is_valid_id(&id) {
        return Err(bad(format!("{at}.id: 使えない ID です: {id}")));
    }
    let files_v = o
        .get("files")
        .and_then(Value::as_array)
        .ok_or_else(|| bad(format!("{at}.files: 配列がありません")))?;
    if files_v.is_empty() || files_v.len() > MAX_FILES {
        return Err(bad(format!("{at}.files: 1〜{MAX_FILES} 個にしてください")));
    }
    let mut files: Vec<(String, Vec<u8>)> = Vec::new();
    let mut total = 0usize;
    for (i, f) in files_v.iter().enumerate() {
        let fat = format!("{at}.files[{i}]");
        let fo = f
            .as_object()
            .ok_or_else(|| bad(format!("{fat}: オブジェクトではありません")))?;
        let path = fo
            .get("path")
            .and_then(Value::as_str)
            .ok_or_else(|| bad(format!("{fat}.path: 文字列がありません")))?;
        if !is_safe_relative_path(path) || path.split('/').any(|s| s.len() > MAX_SEGMENT_BYTES) {
            return Err(bad(format!(
                "{fat}.path: ディレクトリ内の相対パスにしてください（`..`・絶対パス・長すぎる名前は不可）: {path}"
            )));
        }
        if files.iter().any(|(p, _)| p == path) {
            return Err(bad(format!("{fat}.path: 同じパスが2つあります: {path}")));
        }
        let b64 = fo
            .get("content_base64")
            .and_then(Value::as_str)
            .ok_or_else(|| bad(format!("{fat}.content_base64: 文字列がありません")))?;
        // デコード前に大きさを見て、巨大な確保をしない
        if b64.len() / 4 * 3 > MAX_ACTION_BYTES + 3 {
            return Err(bad(format!("{at}: ファイルが大きすぎます（合計 16 MiB まで）")));
        }
        let bytes = base64_decode(b64).map_err(|e| bad(format!("{fat}.content_base64: {e}")))?;
        total += bytes.len();
        if total > MAX_ACTION_BYTES {
            return Err(bad(format!("{at}: ファイルが大きすぎます（合計 16 MiB まで）")));
        }
        files.push((path.to_owned(), bytes));
    }
    // ファイルとディレクトリが同じ名前になる並び（`a` と `a/b`）は作れない
    let paths: BTreeSet<&str> = files.iter().map(|(p, _)| p.as_str()).collect();
    for p in &paths {
        let mut prefix = String::new();
        for seg in p.split('/').take(p.split('/').count() - 1) {
            if !prefix.is_empty() {
                prefix.push('/');
            }
            prefix.push_str(seg);
            if paths.contains(prefix.as_str()) {
                return Err(bad(format!(
                    "{at}: ファイルとディレクトリの名前が重なっています: {prefix}"
                )));
            }
        }
    }
    let atact = files
        .iter()
        .find(|(p, _)| p == ACTION_FILE)
        .ok_or_else(|| bad(format!("{at}: {ACTION_FILE} がありません")))?;
    let json: Value = serde_json::from_slice(&atact.1)
        .map_err(|e| bad(format!("{at}: {ACTION_FILE} を JSON として読めません: {e}")))?;
    let def = parse_action_file(&json).map_err(|e| bad(format!("{at}: {ACTION_FILE}: {e}")))?;
    Ok(PackedAction { id, def, files })
}

// ---------------------------------------------------------------------------
// 取り込みの計画
// ---------------------------------------------------------------------------

#[derive(Clone, PartialEq, Eq)]
enum Decision {
    Add,
    Rename(String),
    Overwrite,
    Skip,
}

impl Decision {
    fn outcome(&self, existed: bool) -> ImportOutcome {
        match self {
            Self::Add => ImportOutcome::Added,
            Self::Rename(_) => ImportOutcome::Renamed,
            Self::Overwrite if existed => ImportOutcome::Overwritten,
            Self::Overwrite => ImportOutcome::Added,
            Self::Skip => ImportOutcome::Skipped,
        }
    }
}

/// `<base>-2`, `<base>-3` … のうち、使われていない最初の ID。
fn free_id(base: &str, taken: impl Fn(&str) -> bool) -> String {
    for n in 2u32.. {
        let suffix = format!("-{n}");
        let keep = 64 - suffix.len();
        let cut: String = base.chars().take(keep).collect();
        let candidate = format!("{cut}{suffix}");
        if !taken(&candidate) {
            return candidate;
        }
    }
    unreachable!("u32 を使い切ることはない")
}

/// 取り込みで書き換える前の状態（失敗したら戻す）。
enum Done {
    Action { id: String, had_backup: bool },
    Macro { id: String, old: Option<Vec<u8>> },
}

fn stage_dir(store: &Store, id: &str) -> std::path::PathBuf {
    store.actions_dir().join(format!(".import-stage-{id}"))
}

fn backup_dir(store: &Store, id: &str) -> std::path::PathBuf {
    store.actions_dir().join(format!(".import-backup-{id}"))
}

fn remove_dir_quiet(p: &Path) {
    let _ = std::fs::remove_dir_all(p);
}

fn write_staged(root: &Path, files: &[(String, Vec<u8>)]) -> std::io::Result<()> {
    for (path, bytes) in files {
        let full = root.join(path);
        if let Some(parent) = full.parent() {
            std::fs::create_dir_all(parent)?;
        }
        let mut f = std::fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&full)?;
        f.write_all(bytes)?;
        f.sync_all()?;
    }
    Ok(())
}

impl MacroService {
    /// §4.28 `bundle.export`。保存済みのファイルから作る（書かない）。
    pub(super) fn export_bundle(&self, p: BundleExportParams) -> Result<BundleExportResult, ErrorBody> {
        let approvals = self.store.load_approvals();
        let mut macros = Vec::new();
        let mut action_ids: BTreeSet<String> = BTreeSet::new();
        match p.kind {
            BundleKind::Macro => {
                let load = |id: &str| -> Result<Option<(Macro, MacroDto)>, ErrorBody> {
                    let Some(m) = load_macro(&self.store, &approvals, id).map_err(io_err)? else {
                        return Ok(None);
                    };
                    m.parsed.map(Some).map_err(|e| {
                        err(
                            ErrorCode::InvalidDefinition,
                            format!("{id}.atmacro を読めません: {e}"),
                        )
                    })
                };
                let (mac, dto) = load(&p.id)?
                    .ok_or_else(|| err(ErrorCode::NotFound, format!("マクロ {} がありません", p.id)))?;
                action_ids.extend(mac.custom_action_ids());
                macros.push(dto);
                let callees = resolve_calls(&mac, |id| {
                    let (callee, dto) = load(id)?.ok_or_else(|| {
                        err(
                            ErrorCode::InvalidDefinition,
                            format!("呼び先のマクロ {id} がありません"),
                        )
                    })?;
                    macros.push(dto);
                    Ok(callee)
                })
                .map_err(|e: CallError<ErrorBody>| {
                    let message = e.graph_message();
                    match e {
                        CallError::Lookup(e) => e,
                        _ => err(ErrorCode::InvalidDefinition, message.unwrap_or_default()),
                    }
                })?;
                action_ids.extend(callees.iter().flat_map(Macro::custom_action_ids));
                if macros.len() > MAX_ITEMS || action_ids.len() > MAX_ITEMS {
                    return Err(err(
                        ErrorCode::InvalidDefinition,
                        format!("書き出すマクロ・アクションは {MAX_ITEMS} 個までです"),
                    ));
                }
            }
            BundleKind::Action => {
                action_ids.insert(p.id.clone());
            }
        }
        let mut actions = Vec::new();
        for id in &action_ids {
            let a = inspect_action(&self.store, &approvals, id)
                .map_err(io_err)?
                .ok_or_else(|| {
                    if p.kind == BundleKind::Action {
                        err(ErrorCode::NotFound, format!("アクション {id} がありません"))
                    } else {
                        err(
                            ErrorCode::InvalidDefinition,
                            format!("マクロが呼んでいるアクション {id} がありません"),
                        )
                    }
                })?;
            if let Err(e) = &a.def {
                return Err(err(
                    ErrorCode::InvalidDefinition,
                    format!("アクション {id} を読めません: {e}"),
                ));
            }
            actions.push(PackAction {
                id: id.clone(),
                files: a
                    .scan
                    .files
                    .iter()
                    .map(|f| PackFile {
                        path: f.path.clone(),
                        content_base64: base64_encode(&f.bytes),
                    })
                    .collect(),
            });
        }
        let pack = PackDto {
            format: PACK_FORMAT,
            macros,
            actions,
        };
        let size = serde_json::to_vec(&pack).map(|b| b.len()).unwrap_or(usize::MAX);
        if size > MAX_PACK_BYTES {
            return Err(err(
                ErrorCode::InvalidDefinition,
                format!(
                    "書き出す内容が大きすぎます（{} MiB まで）",
                    MAX_PACK_BYTES / 1024 / 1024
                ),
            ));
        }
        Ok(BundleExportResult { pack })
    }

    /// §4.29 `bundle.inspect`。検証して中身と ID の重なりを返す（書かない）。
    pub(super) fn inspect_bundle(&self, pack: &Value) -> Result<BundleInspectResult, ErrorBody> {
        let parsed = parse_pack(pack)?;
        Ok(BundleInspectResult {
            macros: parsed
                .macros
                .iter()
                .map(|m| PackMacroInfo {
                    id: m.mac.id.clone(),
                    name: m.mac.name.clone(),
                    action_count: m.mac.actions.len() as u32,
                    uses: m.mac.custom_action_ids(),
                    calls: m.mac.called_macro_ids(),
                    exists: self.store.macro_exists(&m.mac.id),
                })
                .collect(),
            actions: parsed
                .actions
                .iter()
                .map(|a| PackActionInfo {
                    id: a.id.clone(),
                    name: a.def.name.clone(),
                    description: a.def.description.clone(),
                    files: a
                        .files
                        .iter()
                        .map(|(path, b)| PackFileInfo {
                            path: path.clone(),
                            size: b.len() as u64,
                        })
                        .collect(),
                    exists: self.store.action_exists(&a.id),
                })
                .collect(),
        })
    }

    /// §4.30 `bundle.import`。
    pub(super) fn import_bundle(&mut self, p: BundleImportParams) -> Result<BundleImportResult, ErrorBody> {
        let parsed = parse_pack(&p.pack)?;
        let store = self.store.clone();

        // 選択（重なる項目だけに効く。書かれていなければスキップ）
        let mut chosen: HashMap<(BundleKind, &str), ConflictResolution> = HashMap::new();
        for r in &p.resolutions {
            let known = match r.kind {
                BundleKind::Macro => parsed.macros.iter().any(|m| m.mac.id == r.id),
                BundleKind::Action => parsed.actions.iter().any(|a| a.id == r.id),
            };
            if !known {
                return Err(bad(format!(
                    "resolutions: .atpack に無い項目を指しています: {:?} {}",
                    r.kind, r.id
                )));
            }
            chosen.insert((r.kind, r.id.as_str()), r.resolution);
        }
        let decide = |kind: BundleKind, id: &str, exists: bool| -> ConflictResolution {
            if exists {
                chosen
                    .get(&(kind, id))
                    .copied()
                    .unwrap_or(ConflictResolution::Skip)
            } else {
                ConflictResolution::Overwrite // 重ならなければ、ただ追加する
            }
        };

        // アクションの扱い
        let action_ids: BTreeSet<&str> = parsed.actions.iter().map(|a| a.id.as_str()).collect();
        let mut taken_actions: BTreeSet<String> = BTreeSet::new();
        let mut action_plan: Vec<(Decision, bool, String)> = Vec::new(); // (扱い, 既存だったか, 最終 ID)
        for a in &parsed.actions {
            let existed = store.action_exists(&a.id);
            let d = match (decide(BundleKind::Action, &a.id, existed), existed) {
                (ConflictResolution::Skip, _) => Decision::Skip,
                (ConflictResolution::Overwrite, false) => Decision::Add,
                (ConflictResolution::Overwrite, true) => Decision::Overwrite,
                (ConflictResolution::Rename, _) => Decision::Rename(free_id(&a.id, |c| {
                    store.action_exists(c) || action_ids.contains(c) || taken_actions.contains(c)
                })),
            };
            let final_id = match &d {
                Decision::Rename(n) => n.clone(),
                _ => a.id.clone(),
            };
            if d != Decision::Skip {
                taken_actions.insert(final_id.clone());
            }
            action_plan.push((d, existed, final_id));
        }
        let renamed_actions: HashMap<&str, &str> = parsed
            .actions
            .iter()
            .zip(&action_plan)
            .filter(|(_, (d, _, _))| matches!(d, Decision::Rename(_)))
            .map(|(a, (_, _, n))| (a.id.as_str(), n.as_str()))
            .collect();

        // マクロの扱い
        let macro_ids: BTreeSet<&str> = parsed.macros.iter().map(|m| m.mac.id.as_str()).collect();
        let mut taken_macros: BTreeSet<String> = BTreeSet::new();
        let mut macro_plan: Vec<(Decision, bool, String)> = Vec::new();
        for m in &parsed.macros {
            let id = &m.mac.id;
            let existed = store.macro_exists(id);
            let d = match (decide(BundleKind::Macro, id, existed), existed) {
                (ConflictResolution::Skip, _) => Decision::Skip,
                (ConflictResolution::Overwrite, false) => Decision::Add,
                (ConflictResolution::Overwrite, true) => Decision::Overwrite,
                (ConflictResolution::Rename, _) => Decision::Rename(free_id(id, |c| {
                    store.macro_exists(c) || macro_ids.contains(c) || taken_macros.contains(c)
                })),
            };
            let final_id = match &d {
                Decision::Rename(n) => n.clone(),
                _ => id.clone(),
            };
            if d != Decision::Skip {
                taken_macros.insert(final_id.clone());
            }
            macro_plan.push((d, existed, final_id));
        }

        let renamed_macros: HashMap<&str, &str> = parsed
            .macros
            .iter()
            .zip(&macro_plan)
            .filter(|(_, (d, _, _))| matches!(d, Decision::Rename(_)))
            .map(|(m, (_, _, n))| (m.mac.id.as_str(), n.as_str()))
            .collect();

        // 書くマクロの全文を作って、もう一度検証する（参照の書き換え後の形）。
        // スキップしたアクションを呼ぶマクロは、既存のアクションの引数の定義に合うことも確かめる。
        let approvals = store.load_approvals();
        let mut rendered: Vec<Option<String>> = Vec::new();
        let mut written: Vec<Macro> = Vec::new();
        for (m, (d, _, final_id)) in parsed.macros.iter().zip(&macro_plan) {
            if *d == Decision::Skip {
                rendered.push(None);
                continue;
            }
            let mut dto = m.dto.clone();
            dto.id = final_id.clone();
            for (ai, act) in dto.actions.iter_mut().enumerate() {
                if let MacroActionDto::CallMacro { target } = act
                    && let Some(new) = renamed_macros.get(target.as_str())
                {
                    *target = (*new).to_owned();
                }
                if let MacroActionDto::Custom { action, params } = act {
                    if let Some(new) = renamed_actions.get(action.as_str()) {
                        *action = (*new).to_owned();
                        continue;
                    }
                    let skipped = parsed
                        .actions
                        .iter()
                        .zip(&action_plan)
                        .any(|(a, (ad, _, _))| a.id == *action && *ad == Decision::Skip);
                    if skipped {
                        let at = format!("macros {}: actions[{ai}]", m.mac.id);
                        let existing = inspect_action(&store, &approvals, action)
                            .map_err(io_err)?
                            .and_then(|x| x.def.ok())
                            .ok_or_else(|| {
                                bad(format!(
                                    "{at}: 既にあるアクション {action} を読めません。別の ID で追加するか上書きしてください"
                                ))
                            })?;
                        check_custom_params(&existing, params, &at).map_err(|e| {
                            bad(format!(
                                "{e}（既にあるアクション {action} と引数が合いません。別の ID で追加するか上書きしてください）"
                            ))
                        })?;
                    }
                }
            }
            let text = render_macro_file(&dto);
            let v: Value =
                serde_json::from_str(&text).map_err(|e| err(ErrorCode::Internal, e.to_string()))?;
            let mac = parse_macro_file(&v).map_err(|e| bad(format!("macros {}: {e}", m.mac.id)))?;
            written.push(mac);
            rendered.push(Some(text));
        }

        // 取り込んだ後の状態（書くもの＋残る既存のマクロ）で、呼び出しに循環などが無いこと
        for mac in &written {
            resolve_calls(mac, |id| {
                if let Some(w) = written.iter().find(|w| w.id == id) {
                    return Ok(w.clone());
                }
                load_macro(&store, &approvals, id)
                    .ok()
                    .flatten()
                    .and_then(|x| x.parsed.ok())
                    .map(|(x, _)| x)
                    .ok_or_else(|| {
                        format!(
                            "既にあるマクロ {id} を読めないか、呼び先がありません。別の ID で追加するか上書きしてください"
                        )
                    })
            })
            .map_err(|e| bad(format!("macros {}: {}", mac.id, call_message(e))))?;
        }

        // --- ここから書く。まず一時ディレクトリに用意する ---
        let actions_dir = store.actions_dir();
        let writing: Vec<usize> = (0..parsed.actions.len())
            .filter(|&i| action_plan[i].0 != Decision::Skip)
            .collect();
        for &i in &writing {
            let fid = &action_plan[i].2;
            remove_dir_quiet(&stage_dir(&store, fid));
            remove_dir_quiet(&backup_dir(&store, fid));
        }
        let cleanup_stage = |store: &Store| {
            for &i in &writing {
                remove_dir_quiet(&stage_dir(store, &action_plan[i].2));
            }
        };
        if !writing.is_empty() {
            std::fs::create_dir_all(&actions_dir).map_err(io_err)?;
        }
        for &i in &writing {
            let stage = stage_dir(&store, &action_plan[i].2);
            if let Err(e) =
                std::fs::create_dir_all(&stage).and_then(|()| write_staged(&stage, &parsed.actions[i].files))
            {
                cleanup_stage(&store);
                return Err(io_err(e));
            }
        }

        // 差し替える。失敗したら逆順で戻す
        let mut done: Vec<Done> = Vec::new();
        let result: Result<(), std::io::Error> = (|| {
            for &i in &writing {
                let fid = &action_plan[i].2;
                let target = store.action_dir(fid);
                let had_backup = std::fs::symlink_metadata(&target).is_ok();
                if had_backup {
                    std::fs::rename(&target, backup_dir(&store, fid))?;
                }
                done.push(Done::Action {
                    id: fid.clone(),
                    had_backup,
                });
                std::fs::rename(stage_dir(&store, fid), &target)?;
            }
            for (i, text) in rendered.iter().enumerate() {
                let Some(text) = text else { continue };
                let fid = &macro_plan[i].2;
                let old = store.read_macro(fid)?;
                done.push(Done::Macro {
                    id: fid.clone(),
                    old: old.clone(),
                });
                store.write_macro(fid, text.as_bytes())?;
            }
            Ok(())
        })();
        if let Err(e) = result {
            for d in done.into_iter().rev() {
                match d {
                    Done::Macro { id, old: Some(old) } => {
                        let _ = store.write_macro(&id, &old);
                    }
                    Done::Macro { id, old: None } => {
                        let _ = store.delete_macro(&id);
                    }
                    Done::Action { id, had_backup } => {
                        let _ = store.remove_action_dir(&id);
                        if had_backup {
                            let _ = std::fs::rename(backup_dir(&store, &id), store.action_dir(&id));
                        }
                    }
                }
            }
            cleanup_stage(&store);
            return Err(io_err(e));
        }
        for &i in &writing {
            remove_dir_quiet(&backup_dir(&store, &action_plan[i].2));
        }

        // 取り込んだものはすべて未承認にする（残っていた承認記録は消す。上書きしたものも同じ）
        let mut approvals: Approvals = store.load_approvals();
        let mut dirty = false;
        for &i in &writing {
            dirty |= approvals.actions.remove(&action_plan[i].2).is_some();
        }
        for (i, text) in rendered.iter().enumerate() {
            if text.is_some() {
                dirty |= approvals.macros.remove(&macro_plan[i].2).is_some();
            }
        }
        if dirty && let Err(e) = store.save_approvals(&approvals) {
            // ファイルは書き終わっている。承認記録が残っていても、中身のハッシュが違えば動かない（modified）
            log::warn!("取り込み後に承認記録を更新できませんでした: {e}");
        }

        // イベントと結果
        let mut result_actions = Vec::new();
        for (a, (d, existed, fid)) in parsed.actions.iter().zip(&action_plan) {
            if *d != Decision::Skip {
                self.broadcaster.send(&Event::ActionChanged(ActionChanged {
                    id: fid.clone(),
                    status: ApprovalStatus::Unapproved,
                    message: Some("取り込みました。承認が必要です".into()),
                }));
            }
            result_actions.push(ImportedItem {
                id: a.id.clone(),
                outcome: d.outcome(*existed),
                new_id: matches!(d, Decision::Rename(_)).then(|| fid.clone()),
            });
        }
        let mut result_macros = Vec::new();
        for ((m, (d, existed, fid)), text) in parsed.macros.iter().zip(&macro_plan).zip(&rendered) {
            if let Some(text) = text {
                self.broadcaster.send(&Event::MacroChanged(MacroChanged {
                    id: fid.clone(),
                    change: if *existed && !matches!(d, Decision::Rename(_)) {
                        MacroChangeKind::Updated
                    } else {
                        MacroChangeKind::Created
                    },
                    revision: Some(sha256_hex(text.as_bytes())),
                }));
            }
            result_macros.push(ImportedItem {
                id: m.mac.id.clone(),
                outcome: d.outcome(*existed),
                new_id: matches!(d, Decision::Rename(_)).then(|| fid.clone()),
            });
        }
        log::info!(
            "インポート: マクロ {} 件・アクション {} 件を未承認で取り込みました",
            result_macros
                .iter()
                .filter(|r| r.outcome != ImportOutcome::Skipped)
                .count(),
            result_actions
                .iter()
                .filter(|r| r.outcome != ImportOutcome::Skipped)
                .count(),
        );
        Ok(BundleImportResult {
            macros: result_macros,
            actions: result_actions,
        })
    }
}
