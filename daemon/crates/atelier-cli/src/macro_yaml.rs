//! マクロの YAML（`atelier macro export` / `diff` / `apply`）。
//!
//! ```yaml
//! revision: 9f2c…          # 読んだ時点のファイルのハッシュ（新しいマクロには書かない）
//! id: hello
//! name: あいさつ
//! actions:
//! - type: run_command
//!   command: echo hello
//! ```
//!
//! `actions` の形は IPC の Action（ipc.md）そのもの。検証はデーモンがする。ここでは、綴りを間違えたキーが
//! 黙って捨てられないように、知らないキーだけを断る。

use atelier_ipc::message::MacroDto;
use serde::Serialize;
use serde_json::Value;

/// 読んだ YAML。
#[derive(Debug)]
pub struct MacroDoc {
    pub revision: Option<String>,
    pub definition: MacroDto,
}

/// アクションの `type` ごとの、`type` 以外に書けるキー。知らない `type` は `None`。
fn action_keys(kind: &str) -> Option<&'static [&'static str]> {
    Some(match kind {
        "send_keys" => &["keys"],
        "paste_text" => &["text", "expand"],
        "open_app" => &["app"],
        "open_url" => &["url"],
        "media" => &["command"],
        "run_command" | "transform_paste" => &["command", "timeout_ms"],
        "delay" => &["ms"],
        "notify" => &["text", "title"],
        "custom" => &["action", "params"],
        "call_macro" => &["macro"],
        _ => return None,
    })
}

pub fn parse(text: &str) -> Result<MacroDoc, String> {
    let mut v: Value = serde_norway::from_str(text).map_err(|e| format!("YAML を読めません: {e}"))?;
    let o = v
        .as_object_mut()
        .ok_or("YAML の一番外側は id / name / actions を持つマップにしてください")?;
    for key in o.keys() {
        if !matches!(key.as_str(), "revision" | "id" | "name" | "actions" | "format") {
            return Err(format!("知らないキーです: {key}"));
        }
    }
    let revision = match o.remove("revision") {
        None | Some(Value::Null) => None,
        Some(Value::String(s)) => Some(s),
        Some(_) => return Err("revision は文字列にしてください".into()),
    };
    if let Some(actions) = o.get("actions").and_then(Value::as_array) {
        for (i, action) in actions.iter().enumerate() {
            let Some(map) = action.as_object() else {
                continue; // 形の誤りは下の読み込みで分かる
            };
            let Some(keys) = map.get("type").and_then(Value::as_str).and_then(action_keys) else {
                continue;
            };
            if let Some(unknown) = map.keys().find(|k| *k != "type" && !keys.contains(&k.as_str())) {
                return Err(format!("actions[{i}]: 知らないキーです: {unknown}"));
            }
        }
    }
    let definition = serde_json::from_value(v).map_err(|e| format!("マクロの形が違います: {e}"))?;
    Ok(MacroDoc { revision, definition })
}

/// マクロを YAML にする（`revision` があれば先頭に書く）。
pub fn render(definition: &MacroDto, revision: Option<&str>) -> Result<String, String> {
    #[derive(Serialize)]
    struct Out<'a> {
        #[serde(skip_serializing_if = "Option::is_none")]
        revision: Option<&'a str>,
        id: &'a str,
        name: &'a str,
        actions: &'a [atelier_ipc::message::MacroActionDto],
    }
    serde_norway::to_string(&Out {
        revision,
        id: &definition.id,
        name: &definition.name,
        actions: &definition.actions,
    })
    .map_err(|e| format!("YAML を作れません: {e}"))
}

/// `.atmacro` の全文（JSON）を、差分で読み比べるための YAML にする。読めなければそのまま返す。
pub fn from_file(text: &str) -> String {
    serde_json::from_str::<MacroDto>(text)
        .ok()
        .and_then(|d| render(&d, None).ok())
        .unwrap_or_else(|| text.to_owned())
}

/// 行の差分。各行の先頭は `-`（消える）/ `+`（増える）/ 空白（同じ）。
pub fn line_diff(before: &str, after: &str) -> Vec<String> {
    let a: Vec<&str> = before.lines().collect();
    let b: Vec<&str> = after.lines().collect();
    // 最長共通部分列の長さの表。マクロは 100 アクションまでなので、この素直な方法で足りる
    let mut len = vec![vec![0u32; b.len() + 1]; a.len() + 1];
    for i in (0..a.len()).rev() {
        for j in (0..b.len()).rev() {
            len[i][j] = if a[i] == b[j] {
                len[i + 1][j + 1] + 1
            } else {
                len[i + 1][j].max(len[i][j + 1])
            };
        }
    }
    let (mut i, mut j) = (0, 0);
    let mut out = Vec::new();
    while i < a.len() || j < b.len() {
        if i < a.len() && j < b.len() && a[i] == b[j] {
            out.push(format!("  {}", a[i]));
            i += 1;
            j += 1;
        } else if i < a.len() && (j == b.len() || len[i + 1][j] >= len[i][j + 1]) {
            out.push(format!("- {}", a[i]));
            i += 1;
        } else {
            out.push(format!("+ {}", b[j]));
            j += 1;
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use atelier_ipc::message::MacroActionDto as A;
    use serde_json::json;

    fn all_actions() -> MacroDto {
        let params = json!({"scene": "1", "fade": 300, "on": true, "ratio": 0.5})
            .as_object()
            .unwrap()
            .clone();
        MacroDto {
            id: "all".into(),
            name: "true".into(),
            actions: vec![
                A::SendKeys {
                    keys: vec!["LCTL".into(), "1".into()],
                },
                A::PasteText {
                    text: "  頭に空白\n2行目 # コメントではない: \"x\"\n\n".into(),
                    expand: true,
                },
                A::PasteText {
                    text: "null".into(),
                    expand: false,
                },
                A::OpenApp { app: "123".into() },
                A::OpenUrl {
                    url: "https://example.com/?a=1&b=2#x".into(),
                },
                A::Media {
                    command: "mute".into(),
                },
                A::RunCommand {
                    command: "printf 'a\\tb'\t| cat\r\necho ~".into(),
                    timeout_ms: Some(5),
                },
                A::TransformPaste {
                    command: "- not a list".into(),
                    timeout_ms: None,
                },
                A::Delay { ms: 0 },
                A::Notify {
                    text: "{x}".into(),
                    title: Some("".into()),
                },
                A::Custom {
                    action: "obs".into(),
                    params,
                },
                A::CallMacro {
                    target: "other".into(),
                },
            ],
        }
    }

    #[test]
    fn render_then_parse_returns_the_same_macro() {
        let def = all_actions();
        let text = render(&def, Some("0123")).unwrap();
        let doc = parse(&text).unwrap();
        assert_eq!(doc.definition, def, "{text}");
        assert_eq!(doc.revision.as_deref(), Some("0123"));
        assert_eq!(parse(&render(&def, None).unwrap()).unwrap().revision, None);
        // ファイル（JSON）から作った YAML も同じ中身
        let file = serde_json::to_string(&def).unwrap();
        assert_eq!(parse(&from_file(&file)).unwrap().definition, def);
    }

    #[test]
    fn typos_are_not_silently_dropped() {
        let base = "id: a\nname: a\nactions:\n";
        let e = parse(&format!(
            "{base}- type: run_command\n  command: ls\n  timeout: 5\n"
        ))
        .unwrap_err();
        assert!(e.contains("timeout"), "{e}");
        assert!(
            parse("id: a\nnmae: a\nactions: []\n")
                .unwrap_err()
                .contains("nmae")
        );
        assert!(parse(&format!("{base}- type: shout\n")).is_err());
        assert!(parse("- a\n").is_err());
    }

    #[test]
    fn diff_marks_removed_and_added_lines() {
        assert_eq!(line_diff("a\nb\nc", "a\nc\nd"), ["  a", "- b", "  c", "+ d"]);
        assert_eq!(line_diff("", "x"), ["+ x"]);
    }
}
