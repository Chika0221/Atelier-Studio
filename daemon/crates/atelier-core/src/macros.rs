//! マクロとユーザー定義アクションのモデルと検証（ipc.md「マクロ・ユーザー定義アクションの共通事項」）。
//!
//! I/O は持たない。JSON（`serde_json::Value`）を受け取って、スキーマに合うかを確かめて型に詰める。
//! IPC から来たマクロ（`macro.plan`）も、ディスクの `.atmacro` も、同じ [`parse_macro`] を通す
//! （検証の入り口を1か所にする）。
//!
//! エラーは「どこが・なぜ」を日本語で返す（例: `actions[0].keys[1]: 知らないキー名です: HYPER`）。

use serde_json::{Map, Value};

/// `.atmacro` / `action.atact` の形式バージョン。
pub const FORMAT_VERSION: u64 = 1;

/// `run_command` のタイムアウトの既定値。
pub const RUN_COMMAND_TIMEOUT_MS: u64 = 30_000;
/// `transform_paste` のタイムアウトの既定値。
pub const TRANSFORM_PASTE_TIMEOUT_MS: u64 = 60_000;
/// ユーザー定義アクションのタイムアウトの既定値。
pub const CUSTOM_ACTION_TIMEOUT_MS: u64 = 30_000;

const MAX_ACTIONS: usize = 100;
const MAX_KEYS: usize = 8;
const MAX_NAME_CHARS: usize = 100;
const MAX_DELAY_MS: u64 = 600_000;
const MAX_TIMEOUT_MS: u64 = 3_600_000;

// ---------------------------------------------------------------------------
// モデル
// ---------------------------------------------------------------------------

/// マクロ1個。
#[derive(Debug, Clone, PartialEq)]
pub struct Macro {
    pub id: String,
    pub name: String,
    pub actions: Vec<Action>,
}

/// アクション1個（ipc.md「Action」）。
#[derive(Debug, Clone, PartialEq)]
pub enum Action {
    /// 同時押し。`keys` は書かれたままの名前（[`key_usage`] で必ず引ける）。
    SendKeys {
        keys: Vec<String>,
    },
    PasteText {
        text: String,
    },
    OpenApp {
        app: String,
    },
    RunCommand {
        command: String,
        timeout_ms: u64,
    },
    TransformPaste {
        command: String,
        timeout_ms: u64,
    },
    Delay {
        ms: u64,
    },
    Notify {
        text: String,
        title: Option<String>,
    },
    Custom {
        action: String,
        params: Map<String, Value>,
    },
}

impl Action {
    /// `type` の名前（エラーメッセージ用）。
    pub fn type_name(&self) -> &'static str {
        match self {
            Self::SendKeys { .. } => "send_keys",
            Self::PasteText { .. } => "paste_text",
            Self::OpenApp { .. } => "open_app",
            Self::RunCommand { .. } => "run_command",
            Self::TransformPaste { .. } => "transform_paste",
            Self::Delay { .. } => "delay",
            Self::Notify { .. } => "notify",
            Self::Custom { .. } => "custom",
        }
    }
}

impl Macro {
    /// このマクロが呼ぶユーザー定義アクションの ID（重複なし・出てきた順）。
    pub fn custom_action_ids(&self) -> Vec<String> {
        let mut ids: Vec<String> = Vec::new();
        for a in &self.actions {
            if let Action::Custom { action, .. } = a
                && !ids.contains(action)
            {
                ids.push(action.clone());
            }
        }
        ids
    }
}

/// ユーザー定義アクションの定義（`action.atact`）。
#[derive(Debug, Clone, PartialEq)]
pub struct ActionDef {
    pub name: String,
    pub description: Option<String>,
    pub params: Vec<ParamDef>,
    pub run: RunSpec,
    pub timeout_ms: Option<u64>,
}

/// OS 別のスクリプト（アクションのディレクトリからの相対パス）。
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct RunSpec {
    pub linux: Option<String>,
    pub windows: Option<String>,
}

/// 引数の型。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ParamKind {
    String,
    Number,
    Boolean,
    Choice,
}

impl ParamKind {
    fn parse(s: &str) -> Option<Self> {
        Some(match s {
            "string" => Self::String,
            "number" => Self::Number,
            "boolean" => Self::Boolean,
            "choice" => Self::Choice,
            _ => return None,
        })
    }
}

/// 引数の定義1個。
#[derive(Debug, Clone, PartialEq)]
pub struct ParamDef {
    pub name: String,
    pub kind: ParamKind,
    pub required: bool,
    pub description: Option<String>,
    pub default: Option<Value>,
    pub choices: Vec<String>,
}

impl ParamDef {
    /// 値がこの引数の型に合うか。
    fn accepts(&self, v: &Value) -> bool {
        match self.kind {
            ParamKind::String => v.is_string(),
            ParamKind::Number => v.is_number(),
            ParamKind::Boolean => v.is_boolean(),
            ParamKind::Choice => v.as_str().is_some_and(|s| self.choices.iter().any(|c| c == s)),
        }
    }
}

// ---------------------------------------------------------------------------
// ID
// ---------------------------------------------------------------------------

/// マクロ・アクションの ID として使えるか（`^[a-z0-9][a-z0-9_-]{0,63}$`）。
///
/// ファイル名・ディレクトリ名にそのまま使うので、`/` や `..` を入れられないようにしている。
pub fn is_valid_id(id: &str) -> bool {
    let b = id.as_bytes();
    !b.is_empty()
        && b.len() <= 64
        && (b[0].is_ascii_lowercase() || b[0].is_ascii_digit())
        && b.iter()
            .all(|&c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == b'_' || c == b'-')
}

/// 引数名として使えるか（`^[a-z][a-z0-9_]{0,31}$`）。環境変数名 `ATELIER_ARG_<NAME>` になる。
fn is_valid_param_name(name: &str) -> bool {
    let b = name.as_bytes();
    !b.is_empty()
        && b.len() <= 32
        && b[0].is_ascii_lowercase()
        && b.iter()
            .all(|&c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == b'_')
}

// ---------------------------------------------------------------------------
// JSON を読む小道具
// ---------------------------------------------------------------------------

fn obj<'a>(v: &'a Value, at: &str) -> Result<&'a Map<String, Value>, String> {
    v.as_object()
        .ok_or_else(|| format!("{at}: オブジェクトではありません"))
}

fn req_str(o: &Map<String, Value>, key: &str, at: &str) -> Result<String, String> {
    match o.get(key) {
        Some(Value::String(s)) => Ok(s.clone()),
        Some(_) => Err(format!("{at}.{key}: 文字列ではありません")),
        None => Err(format!("{at}.{key}: ありません")),
    }
}

fn req_nonempty(o: &Map<String, Value>, key: &str, at: &str) -> Result<String, String> {
    let s = req_str(o, key, at)?;
    if s.trim().is_empty() {
        return Err(format!("{at}.{key}: 空です"));
    }
    Ok(s)
}

fn opt_str(o: &Map<String, Value>, key: &str, at: &str) -> Result<Option<String>, String> {
    match o.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::String(s)) => Ok(Some(s.clone())),
        Some(_) => Err(format!("{at}.{key}: 文字列ではありません")),
    }
}

fn opt_u64(o: &Map<String, Value>, key: &str, at: &str) -> Result<Option<u64>, String> {
    match o.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(v) => v
            .as_u64()
            .map(Some)
            .ok_or_else(|| format!("{at}.{key}: 0 以上の整数ではありません")),
    }
}

fn timeout(o: &Map<String, Value>, at: &str, default: u64) -> Result<u64, String> {
    match opt_u64(o, "timeout_ms", at)? {
        None => Ok(default),
        Some(t) if (1..=MAX_TIMEOUT_MS).contains(&t) => Ok(t),
        Some(_) => Err(format!("{at}.timeout_ms: 1〜{MAX_TIMEOUT_MS} にしてください")),
    }
}

fn check_format(o: &Map<String, Value>) -> Result<(), String> {
    match o.get("format").and_then(Value::as_u64) {
        Some(FORMAT_VERSION) => Ok(()),
        Some(v) => Err(format!("format: 知らない形式のバージョンです: {v}")),
        None => Err("format: ありません".into()),
    }
}

fn check_name(name: &str, at: &str) -> Result<(), String> {
    let n = name.chars().count();
    if name.trim().is_empty() || n > MAX_NAME_CHARS {
        return Err(format!("{at}: 1〜{MAX_NAME_CHARS} 文字にしてください"));
    }
    Ok(())
}

// ---------------------------------------------------------------------------
// マクロ
// ---------------------------------------------------------------------------

/// マクロの JSON（`{id, name, actions}`。`format` があっても無視）を検証して読む。
///
/// `custom` は形だけ確かめる。呼び先のアクションがあるか・引数が合うかは [`check_custom_params`] で別に確かめる
/// （アクションの定義はファイルにあり、core は I/O を持たないため）。
pub fn parse_macro(v: &Value) -> Result<Macro, String> {
    let o = obj(v, "macro")?;
    let id = req_str(o, "id", "macro")?;
    if !is_valid_id(&id) {
        return Err(format!(
            "id: 使えない ID です: {id}（英小文字・数字・_・- の 64 文字以内。先頭は英小文字か数字）"
        ));
    }
    let name = req_str(o, "name", "macro")?;
    check_name(&name, "name")?;
    let actions = match o.get("actions") {
        Some(Value::Array(a)) => a,
        Some(_) => return Err("actions: 配列ではありません".into()),
        None => return Err("actions: ありません".into()),
    };
    if actions.is_empty() || actions.len() > MAX_ACTIONS {
        return Err(format!("actions: 1〜{MAX_ACTIONS} 個にしてください"));
    }
    let actions = actions
        .iter()
        .enumerate()
        .map(|(i, a)| parse_action(a, &format!("actions[{i}]")))
        .collect::<Result<Vec<_>, _>>()?;
    Ok(Macro { id, name, actions })
}

/// `.atmacro` の中身（`format` を含む）を読む。
pub fn parse_macro_file(v: &Value) -> Result<Macro, String> {
    check_format(obj(v, "file")?)?;
    parse_macro(v)
}

fn parse_action(v: &Value, at: &str) -> Result<Action, String> {
    let o = obj(v, at)?;
    let ty = req_str(o, "type", at)?;
    Ok(match ty.as_str() {
        "send_keys" => {
            let keys = match o.get("keys") {
                Some(Value::Array(a)) => a,
                _ => return Err(format!("{at}.keys: 文字列の配列にしてください")),
            };
            if keys.is_empty() || keys.len() > MAX_KEYS {
                return Err(format!("{at}.keys: 1〜{MAX_KEYS} 個にしてください"));
            }
            let mut out = Vec::new();
            let mut seen = Vec::new();
            for (i, k) in keys.iter().enumerate() {
                let Some(name) = k.as_str() else {
                    return Err(format!("{at}.keys[{i}]: 文字列ではありません"));
                };
                let Some(usage) = key_usage(name) else {
                    return Err(format!("{at}.keys[{i}]: 知らないキー名です: {name}"));
                };
                if seen.contains(&usage) {
                    return Err(format!("{at}.keys[{i}]: 同じキーが2回あります: {name}"));
                }
                seen.push(usage);
                out.push(name.to_owned());
            }
            Action::SendKeys { keys: out }
        }
        "paste_text" => {
            let text = req_str(o, "text", at)?;
            if text.is_empty() {
                return Err(format!("{at}.text: 空です"));
            }
            Action::PasteText { text }
        }
        "open_app" => Action::OpenApp {
            app: req_nonempty(o, "app", at)?,
        },
        "run_command" => Action::RunCommand {
            command: req_nonempty(o, "command", at)?,
            timeout_ms: timeout(o, at, RUN_COMMAND_TIMEOUT_MS)?,
        },
        "transform_paste" => Action::TransformPaste {
            command: req_nonempty(o, "command", at)?,
            timeout_ms: timeout(o, at, TRANSFORM_PASTE_TIMEOUT_MS)?,
        },
        "delay" => {
            let Some(ms) = o.get("ms").and_then(Value::as_u64) else {
                return Err(format!("{at}.ms: 0 以上の整数にしてください"));
            };
            if ms > MAX_DELAY_MS {
                return Err(format!("{at}.ms: {MAX_DELAY_MS} 以下にしてください"));
            }
            Action::Delay { ms }
        }
        "notify" => Action::Notify {
            text: req_nonempty(o, "text", at)?,
            title: opt_str(o, "title", at)?,
        },
        "custom" => {
            let action = req_str(o, "action", at)?;
            if !is_valid_id(&action) {
                return Err(format!("{at}.action: 使えない ID です: {action}"));
            }
            let params = match o.get("params") {
                None | Some(Value::Null) => Map::new(),
                Some(Value::Object(m)) => m.clone(),
                Some(_) => return Err(format!("{at}.params: オブジェクトではありません")),
            };
            Action::Custom { action, params }
        }
        other => return Err(format!("{at}: 未知の type: {other}")),
    })
}

/// `custom` の引数が定義に合うか（未知の引数・必須の欠け・型違いはだめ）。
pub fn check_custom_params(def: &ActionDef, params: &Map<String, Value>, at: &str) -> Result<(), String> {
    for key in params.keys() {
        if !def.params.iter().any(|p| &p.name == key) {
            return Err(format!("{at}.params.{key}: このアクションに無い引数です"));
        }
    }
    for p in &def.params {
        match params.get(&p.name) {
            Some(v) if !p.accepts(v) => {
                return Err(format!("{at}.params.{}: 型が合いません（{:?}）", p.name, p.kind));
            }
            None if p.required => return Err(format!("{at}.params.{}: 必須の引数がありません", p.name)),
            _ => {}
        }
    }
    Ok(())
}

/// スクリプトに渡す環境変数（`ATELIER_ARG_<NAME>`）。引数は [`check_custom_params`] 済みであること。
///
/// 値は string / choice はそのまま、number は JSON の数値表記、boolean は `true` / `false`。
/// 省略された引数は `default` があればその値、無ければ渡さない。
pub fn param_env(def: &ActionDef, params: &Map<String, Value>) -> Vec<(String, String)> {
    def.params
        .iter()
        .filter_map(|p| {
            let v = params.get(&p.name).or(p.default.as_ref())?;
            let s = match v {
                Value::String(s) => s.clone(),
                Value::Null => return None,
                other => other.to_string(),
            };
            Some((format!("ATELIER_ARG_{}", p.name.to_ascii_uppercase()), s))
        })
        .collect()
}

// ---------------------------------------------------------------------------
// ユーザー定義アクション
// ---------------------------------------------------------------------------

/// `action.atact` の中身を検証して読む。
pub fn parse_action_file(v: &Value) -> Result<ActionDef, String> {
    let o = obj(v, "action.atact")?;
    check_format(o)?;
    let name = req_str(o, "name", "action.atact")?;
    check_name(&name, "name")?;
    let description = opt_str(o, "description", "action.atact")?;

    let mut params: Vec<ParamDef> = Vec::new();
    match o.get("params") {
        None | Some(Value::Null) => {}
        Some(Value::Array(list)) => {
            for (i, p) in list.iter().enumerate() {
                let at = format!("params[{i}]");
                let po = obj(p, &at)?;
                let pname = req_str(po, "name", &at)?;
                if !is_valid_param_name(&pname) {
                    return Err(format!(
                        "{at}.name: 使えない引数名です: {pname}（英小文字で始まる英小文字・数字・_ の 32 文字以内）"
                    ));
                }
                if params.iter().any(|q| q.name == pname) {
                    return Err(format!("{at}.name: 同じ名前の引数が2つあります: {pname}"));
                }
                let ty = req_str(po, "type", &at)?;
                let kind = ParamKind::parse(&ty).ok_or_else(|| format!("{at}.type: 知らない型です: {ty}"))?;
                let required = match po.get("required") {
                    None | Some(Value::Null) => false,
                    Some(Value::Bool(b)) => *b,
                    Some(_) => return Err(format!("{at}.required: true / false にしてください")),
                };
                let choices = match po.get("choices") {
                    None | Some(Value::Null) => Vec::new(),
                    Some(Value::Array(a)) => a
                        .iter()
                        .map(|c| c.as_str().map(str::to_owned))
                        .collect::<Option<Vec<_>>>()
                        .ok_or_else(|| format!("{at}.choices: 文字列の配列にしてください"))?,
                    Some(_) => return Err(format!("{at}.choices: 文字列の配列にしてください")),
                };
                if kind == ParamKind::Choice && choices.is_empty() {
                    return Err(format!("{at}.choices: type が choice のときは1つ以上必要です"));
                }
                let def = ParamDef {
                    name: pname,
                    kind,
                    required,
                    description: opt_str(po, "description", &at)?,
                    default: po.get("default").filter(|d| !d.is_null()).cloned(),
                    choices,
                };
                if let Some(d) = &def.default
                    && !def.accepts(d)
                {
                    return Err(format!("{at}.default: 型が合いません"));
                }
                params.push(def);
            }
        }
        Some(_) => return Err("params: 配列ではありません".into()),
    }

    let run_obj = match o.get("run") {
        Some(Value::Object(r)) => r,
        _ => return Err("run: OS 別のスクリプトを {\"linux\": \"run.sh\"} の形で書いてください".into()),
    };
    let run = RunSpec {
        linux: opt_str(run_obj, "linux", "run")?,
        windows: opt_str(run_obj, "windows", "run")?,
    };
    for (os, path) in [("linux", &run.linux), ("windows", &run.windows)] {
        if let Some(p) = path
            && !is_safe_relative_path(p)
        {
            return Err(format!("run.{os}: ディレクトリ内の相対パスにしてください: {p}"));
        }
    }
    if run.linux.is_none() && run.windows.is_none() {
        return Err("run: linux か windows のどちらかが必要です".into());
    }
    let timeout_ms = match opt_u64(o, "timeout_ms", "action.atact")? {
        None => None,
        Some(t) if (1..=MAX_TIMEOUT_MS).contains(&t) => Some(t),
        Some(_) => return Err(format!("timeout_ms: 1〜{MAX_TIMEOUT_MS} にしてください")),
    };
    Ok(ActionDef {
        name,
        description,
        params,
        run,
        timeout_ms,
    })
}

/// ディレクトリの外を指さない相対パスか（絶対パス・`..`・空の部分・`\` を拒む）。
pub fn is_safe_relative_path(p: &str) -> bool {
    !p.is_empty()
        && !p.starts_with('/')
        && !p.contains('\\')
        && !p.contains(':')
        && p.split('/')
            .all(|seg| !seg.is_empty() && seg != "." && seg != "..")
}

// ---------------------------------------------------------------------------
// キー名
// ---------------------------------------------------------------------------

/// キー名 → USB HID キーボードページの usage（QMK の基本キーコードと同じ番号）。
///
/// 名前は QMK 風。`KC_` は省略可、大文字小文字は問わない。各行の先頭が代表の名前。
/// OS ごとのキーコード（Linux の evdev・Windows の VK）への変換は PlatformAdapter が持つ。
pub const KEY_NAMES: &[(u8, &[&str])] = &[
    (0x04, &["A"]),
    (0x05, &["B"]),
    (0x06, &["C"]),
    (0x07, &["D"]),
    (0x08, &["E"]),
    (0x09, &["F"]),
    (0x0A, &["G"]),
    (0x0B, &["H"]),
    (0x0C, &["I"]),
    (0x0D, &["J"]),
    (0x0E, &["K"]),
    (0x0F, &["L"]),
    (0x10, &["M"]),
    (0x11, &["N"]),
    (0x12, &["O"]),
    (0x13, &["P"]),
    (0x14, &["Q"]),
    (0x15, &["R"]),
    (0x16, &["S"]),
    (0x17, &["T"]),
    (0x18, &["U"]),
    (0x19, &["V"]),
    (0x1A, &["W"]),
    (0x1B, &["X"]),
    (0x1C, &["Y"]),
    (0x1D, &["Z"]),
    (0x1E, &["1"]),
    (0x1F, &["2"]),
    (0x20, &["3"]),
    (0x21, &["4"]),
    (0x22, &["5"]),
    (0x23, &["6"]),
    (0x24, &["7"]),
    (0x25, &["8"]),
    (0x26, &["9"]),
    (0x27, &["0"]),
    (0x28, &["ENT", "ENTER"]),
    (0x29, &["ESC", "ESCAPE"]),
    (0x2A, &["BSPC", "BACKSPACE", "BSPACE"]),
    (0x2B, &["TAB"]),
    (0x2C, &["SPC", "SPACE"]),
    (0x2D, &["MINS", "MINUS"]),
    (0x2E, &["EQL", "EQUAL"]),
    (0x2F, &["LBRC", "LBRACKET", "LEFT_BRACKET"]),
    (0x30, &["RBRC", "RBRACKET", "RIGHT_BRACKET"]),
    (0x31, &["BSLS", "BSLASH", "BACKSLASH"]),
    (0x32, &["NUHS", "NONUS_HASH"]),
    (0x33, &["SCLN", "SCOLON", "SEMICOLON"]),
    (0x34, &["QUOT", "QUOTE"]),
    (0x35, &["GRV", "GRAVE"]),
    (0x36, &["COMM", "COMMA"]),
    (0x37, &["DOT"]),
    (0x38, &["SLSH", "SLASH"]),
    (0x39, &["CAPS", "CAPSLOCK", "CAPS_LOCK"]),
    (0x3A, &["F1"]),
    (0x3B, &["F2"]),
    (0x3C, &["F3"]),
    (0x3D, &["F4"]),
    (0x3E, &["F5"]),
    (0x3F, &["F6"]),
    (0x40, &["F7"]),
    (0x41, &["F8"]),
    (0x42, &["F9"]),
    (0x43, &["F10"]),
    (0x44, &["F11"]),
    (0x45, &["F12"]),
    (0x46, &["PSCR", "PSCREEN", "PRINT_SCREEN"]),
    (0x47, &["SCRL", "SCROLLLOCK", "SCROLL_LOCK"]),
    (0x48, &["PAUS", "PAUSE"]),
    (0x49, &["INS", "INSERT"]),
    (0x4A, &["HOME"]),
    (0x4B, &["PGUP", "PAGE_UP"]),
    (0x4C, &["DEL", "DELETE"]),
    (0x4D, &["END"]),
    (0x4E, &["PGDN", "PGDOWN", "PAGE_DOWN"]),
    (0x4F, &["RGHT", "RIGHT"]),
    (0x50, &["LEFT"]),
    (0x51, &["DOWN"]),
    (0x52, &["UP"]),
    (0x53, &["NUM", "NUMLOCK", "NUM_LOCK"]),
    (0x54, &["PSLS", "KP_SLASH"]),
    (0x55, &["PAST", "KP_ASTERISK"]),
    (0x56, &["PMNS", "KP_MINUS"]),
    (0x57, &["PPLS", "KP_PLUS"]),
    (0x58, &["PENT", "KP_ENTER"]),
    (0x59, &["P1", "KP_1"]),
    (0x5A, &["P2", "KP_2"]),
    (0x5B, &["P3", "KP_3"]),
    (0x5C, &["P4", "KP_4"]),
    (0x5D, &["P5", "KP_5"]),
    (0x5E, &["P6", "KP_6"]),
    (0x5F, &["P7", "KP_7"]),
    (0x60, &["P8", "KP_8"]),
    (0x61, &["P9", "KP_9"]),
    (0x62, &["P0", "KP_0"]),
    (0x63, &["PDOT", "KP_DOT"]),
    (0x64, &["NUBS", "NONUS_BSLASH", "NONUS_BACKSLASH"]),
    (0x65, &["APP", "APPLICATION"]),
    (0x67, &["PEQL", "KP_EQUAL"]),
    (0x68, &["F13"]),
    (0x69, &["F14"]),
    (0x6A, &["F15"]),
    (0x6B, &["F16"]),
    (0x6C, &["F17"]),
    (0x6D, &["F18"]),
    (0x6E, &["F19"]),
    (0x6F, &["F20"]),
    (0x70, &["F21"]),
    (0x71, &["F22"]),
    (0x72, &["F23"]),
    (0x73, &["F24"]),
    (0x85, &["PCMM", "KP_COMMA"]),
    (0x87, &["INT1", "RO"]),
    (0x88, &["INT2", "KANA"]),
    (0x89, &["INT3", "JYEN"]),
    (0x8A, &["INT4", "HENK"]),
    (0x8B, &["INT5", "MHEN"]),
    (0x90, &["LNG1", "LANG1"]),
    (0x91, &["LNG2", "LANG2"]),
    (0xE0, &["LCTL", "LCTRL", "LEFT_CTRL"]),
    (0xE1, &["LSFT", "LSHIFT", "LEFT_SHIFT"]),
    (0xE2, &["LALT", "LOPT", "LEFT_ALT"]),
    (0xE3, &["LGUI", "LCMD", "LWIN", "LEFT_GUI"]),
    (0xE4, &["RCTL", "RCTRL", "RIGHT_CTRL"]),
    (0xE5, &["RSFT", "RSHIFT", "RIGHT_SHIFT"]),
    (0xE6, &["RALT", "ROPT", "ALGR", "RIGHT_ALT"]),
    (0xE7, &["RGUI", "RCMD", "RWIN", "RIGHT_GUI"]),
];

/// キー名から usage を引く。知らない名前は `None`。
pub fn key_usage(name: &str) -> Option<u8> {
    let upper = name.trim().to_ascii_uppercase();
    let bare = upper.strip_prefix("KC_").unwrap_or(&upper);
    KEY_NAMES
        .iter()
        .find(|(_, names)| names.contains(&bare))
        .map(|(u, _)| *u)
}

/// usage の Ctrl（左）。
pub const USAGE_LCTRL: u8 = 0xE0;
/// usage の C。
pub const USAGE_C: u8 = 0x06;
/// usage の V。
pub const USAGE_V: u8 = 0x19;

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn m(actions: Value) -> Value {
        json!({"format": 1, "id": "m1", "name": "テスト", "actions": actions})
    }

    #[test]
    fn parses_all_action_types_with_defaults() {
        let v = m(json!([
            {"type": "send_keys", "keys": ["LCTL", "kc_c"]},
            {"type": "paste_text", "text": "x"},
            {"type": "open_app", "app": "firefox"},
            {"type": "run_command", "command": "true"},
            {"type": "transform_paste", "command": "cat", "timeout_ms": 5},
            {"type": "delay", "ms": 0},
            {"type": "notify", "text": "t"},
            {"type": "custom", "action": "obs-scene", "params": {"scene": "a"}}
        ]));
        let mac = parse_macro_file(&v).unwrap();
        assert_eq!(mac.actions.len(), 8);
        assert_eq!(
            mac.actions[3],
            Action::RunCommand {
                command: "true".into(),
                timeout_ms: RUN_COMMAND_TIMEOUT_MS
            }
        );
        assert_eq!(
            mac.actions[4],
            Action::TransformPaste {
                command: "cat".into(),
                timeout_ms: 5
            }
        );
        assert_eq!(mac.custom_action_ids(), vec!["obs-scene".to_string()]);
    }

    #[test]
    fn rejects_bad_schema_with_location() {
        let cases = [
            (json!([]), "actions: 1〜"),
            (json!([{"type": "shout"}]), "actions[0]: 未知の type: shout"),
            (
                json!([{"type": "send_keys", "keys": ["LCTL", "HYPER"]}]),
                "actions[0].keys[1]: 知らないキー名です",
            ),
            (
                json!([{"type": "send_keys", "keys": ["A", "kc_a"]}]),
                "同じキーが2回",
            ),
            (json!([{"type": "delay", "ms": 600_001}]), "actions[0].ms"),
            (
                json!([{"type": "run_command", "command": "  "}]),
                "actions[0].command: 空です",
            ),
            (
                json!([{"type": "run_command", "command": "x", "timeout_ms": 0}]),
                "timeout_ms",
            ),
            (json!([{"type": "custom", "action": "../x"}]), "使えない ID"),
        ];
        for (actions, want) in cases {
            let err = parse_macro(&m(actions.clone())).unwrap_err();
            assert!(err.contains(want), "{actions}: {err}");
        }
        assert!(
            parse_macro(&json!({"id": "A B", "name": "x", "actions": []}))
                .unwrap_err()
                .starts_with("id:")
        );
        // ファイルは format が必要
        assert!(
            parse_macro_file(&json!({"id": "a", "name": "x", "actions": [{"type":"delay","ms":1}]})).is_err()
        );
        assert!(
            parse_macro_file(
                &json!({"format": 2, "id": "a", "name": "x", "actions": [{"type":"delay","ms":1}]})
            )
            .unwrap_err()
            .contains("知らない形式")
        );
    }

    #[test]
    fn ids() {
        assert!(is_valid_id("polite"));
        assert!(is_valid_id("0-a_b"));
        assert!(!is_valid_id(""));
        assert!(!is_valid_id("-a"));
        assert!(!is_valid_id("A"));
        assert!(!is_valid_id("a/b"));
        assert!(!is_valid_id(".."));
        assert!(!is_valid_id(&"a".repeat(65)));
    }

    #[test]
    fn key_names() {
        assert_eq!(key_usage("LCTL"), Some(0xE0));
        assert_eq!(key_usage("kc_left_ctrl"), Some(0xE0));
        assert_eq!(key_usage("KC_ENTER"), Some(0x28));
        assert_eq!(key_usage("c"), Some(0x06));
        assert_eq!(key_usage("F24"), Some(0x73));
        assert_eq!(key_usage("MUTE"), None);
        // 名前の重複が無い
        let mut all: Vec<&str> = KEY_NAMES.iter().flat_map(|(_, n)| n.iter().copied()).collect();
        let len = all.len();
        all.sort();
        all.dedup();
        assert_eq!(all.len(), len);
    }

    fn atact() -> Value {
        json!({
            "format": 1,
            "name": "OBS",
            "params": [
                {"name": "scene", "type": "string", "required": true},
                {"name": "fade", "type": "number", "default": 300},
                {"name": "loud", "type": "boolean"},
                {"name": "mode", "type": "choice", "choices": ["cut", "fade"]}
            ],
            "run": {"linux": "run.sh", "windows": "run.ps1"}
        })
    }

    #[test]
    fn action_file_and_params() {
        let def = parse_action_file(&atact()).unwrap();
        assert_eq!(def.params.len(), 4);
        let ok = json!({"scene": "作業中", "loud": true, "mode": "cut"});
        check_custom_params(&def, ok.as_object().unwrap(), "a").unwrap();
        let env = param_env(&def, ok.as_object().unwrap());
        assert_eq!(
            env,
            vec![
                ("ATELIER_ARG_SCENE".into(), "作業中".into()),
                ("ATELIER_ARG_FADE".into(), "300".into()),
                ("ATELIER_ARG_LOUD".into(), "true".into()),
                ("ATELIER_ARG_MODE".into(), "cut".into()),
            ]
        );
        for (params, want) in [
            (json!({}), "必須の引数"),
            (json!({"scene": 1}), "型が合いません"),
            (json!({"scene": "a", "mode": "wipe"}), "型が合いません"),
            (json!({"scene": "a", "x": 1}), "無い引数"),
        ] {
            let err = check_custom_params(&def, params.as_object().unwrap(), "a").unwrap_err();
            assert!(err.contains(want), "{params}: {err}");
        }
    }

    #[test]
    fn action_file_rejects_unsafe_paths_and_types() {
        for (patch, want) in [
            (json!({"run": {"linux": "../x.sh"}}), "相対パス"),
            (json!({"run": {"linux": "/bin/sh"}}), "相対パス"),
            (json!({"run": {}}), "どちらか"),
            (json!({"params": [{"name": "a", "type": "date"}]}), "知らない型"),
            (
                json!({"params": [{"name": "A", "type": "string"}]}),
                "使えない引数名",
            ),
            (json!({"params": [{"name": "a", "type": "choice"}]}), "choices"),
            (
                json!({"params": [{"name": "a", "type": "number", "default": "x"}]}),
                "default",
            ),
        ] {
            let mut v = atact();
            for (k, val) in patch.as_object().unwrap() {
                v[k] = val.clone();
            }
            let err = parse_action_file(&v).unwrap_err();
            assert!(err.contains(want), "{patch}: {err}");
        }
    }
}
