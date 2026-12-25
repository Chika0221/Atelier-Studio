//! `atelier keycodes`: 名前で書けるキーコードの一覧。キーボードもデーモンも無くても使える。

use atelier_core::keycode::KeycodeVersion;
use atelier_core::keycode_names::{LayerOp, dangerous_keycodes, format_keycode, make_layer_key};
use atelier_ipc::message::{KeyboardStatus, Request};
use serde_json::{Value, json};

use crate::commands::{CmdResult, Ctx, call};

struct Entry {
    name: String,
    code: u16,
    description: String,
}

/// 基本キー（0x00〜0xFF）の説明。名前の表は `atelier-core` にあるので、ここは説明だけ持つ。
fn describe(code: u16, name: &str) -> String {
    let short = name.strip_prefix("KC_").unwrap_or(name);
    let fixed = match code {
        0x00 => "何もしない",
        0x01 => "透過（下のレイヤーのキーを使う）",
        0x04..=0x1D => return format!("英字 {short}"),
        0x1E..=0x27 => return format!("数字 {short}"),
        0x28 => "Enter",
        0x29 => "Esc",
        0x2A => "Backspace",
        0x2B => "Tab",
        0x2C => "Space",
        0x2D => "記号 -",
        0x2E => "記号 =",
        0x2F => "記号 [",
        0x30 => "記号 ]",
        0x31 => "記号 \\",
        0x33 => "記号 ;",
        0x34 => "記号 '",
        0x35 => "記号 `",
        0x36 => "記号 ,",
        0x37 => "記号 .",
        0x38 => "記号 /",
        0x39 => "Caps Lock",
        0x3A..=0x45 => return format!("ファンクションキー {short}"),
        0x46 => "Print Screen",
        0x47 => "Scroll Lock",
        0x48 => "Pause",
        0x49 => "Insert",
        0x4A => "Home",
        0x4B => "Page Up",
        0x4C => "Delete",
        0x4D => "End",
        0x4E => "Page Down",
        0x4F => "矢印 右",
        0x50 => "矢印 左",
        0x51 => "矢印 下",
        0x52 => "矢印 上",
        0x65 => "メニュー（アプリケーションキー）",
        0xA5 => "電源",
        0xA6 => "スリープ",
        0xA7 => "スリープ解除",
        0xA8 => "消音（ミュート）",
        0xA9 => "音量を上げる",
        0xAA => "音量を下げる",
        0xAB => "次の曲",
        0xAC => "前の曲",
        0xAD => "再生を停止",
        0xAE => "再生 / 一時停止",
        0xAF => "メディアプレーヤーを開く",
        0xB0 => "取り出し",
        0xB1 => "メール",
        0xB2 => "電卓",
        0xB3 => "マイコンピュータ",
        0xB4 => "Web 検索",
        0xB5 => "Web ホーム",
        0xB6 => "Web 戻る",
        0xB7 => "Web 進む",
        0xB8 => "Web 読み込み中止",
        0xB9 => "Web 再読み込み",
        0xBA => "Web お気に入り",
        0xBB => "早送り",
        0xBC => "巻き戻し",
        0xBD => "画面を明るく",
        0xBE => "画面を暗く",
        0xE0 => "左 Ctrl",
        0xE1 => "左 Shift",
        0xE2 => "左 Alt",
        0xE3 => "左 GUI（Windows / Super キー）",
        0xE4 => "右 Ctrl",
        0xE5 => "右 Shift",
        0xE6 => "右 Alt",
        0xE7 => "右 GUI（Windows / Super キー）",
        _ => "",
    };
    fixed.to_owned()
}

fn entries(version: KeycodeVersion) -> Vec<Entry> {
    let mut out: Vec<Entry> = (0x00..=0xFF)
        .filter_map(|code| {
            let name = format_keycode(version, code);
            (!name.starts_with("0x")).then(|| Entry {
                description: describe(code, &name),
                name,
                code,
            })
        })
        .collect();
    for (op, name, description) in [
        (LayerOp::Momentary, "MO", "押している間だけレイヤー n"),
        (LayerOp::Toggle, "TG", "レイヤー n をオン / オフ"),
        (LayerOp::To, "TO", "レイヤー n に切り替える"),
        (LayerOp::TapToggle, "TT", "普段は MO、連打でレイヤー n に固定"),
        (LayerOp::OneShot, "OSL", "次の1打だけレイヤー n"),
        (LayerOp::Default, "DF", "基本レイヤーを n にする"),
    ] {
        out.push(Entry {
            name: format!("{name}(n)"),
            code: make_layer_key(version, op, 0),
            description: format!("{description}（番号は n=0 の値 + n。n は 0〜31）"),
        });
    }
    for (code, name) in dangerous_keycodes(version) {
        let description = match name {
            "QK_BOOT" => "ブートローダーに入る（このアプリからは書けない）",
            "QK_REBOOT" => "キーボードを再起動する（CLI からは書けない）",
            _ => "キーボードの保存内容を消す（CLI からは書けない）",
        };
        out.push(Entry {
            name: name.to_owned(),
            code,
            description: description.to_owned(),
        });
    }
    out
}

/// 繋がっているキーボードの版。分からなければ `None`（デーモンが無い・未接続・Vialモード）。
fn keyboard_version(ctx: &Ctx) -> Option<KeycodeVersion> {
    let mut c = ctx.connect().ok()?;
    let status: KeyboardStatus = call(&mut c, Request::KeyboardGet).ok()?;
    status
        .keyboard
        .map(|k| KeycodeVersion::from_vial_protocol(k.vial_protocol))
}

pub fn keycodes(ctx: &mut Ctx, search: Option<String>) -> CmdResult {
    let detected = keyboard_version(ctx);
    let version = detected.unwrap_or(KeycodeVersion::V6);
    let needle = search.map(|s| s.to_lowercase()).unwrap_or_default();
    let found: Vec<Entry> = entries(version)
        .into_iter()
        .filter(|e| {
            needle.is_empty()
                || [&e.name, &e.description, &format!("0x{:04X}", e.code)]
                    .iter()
                    .any(|s| s.to_lowercase().contains(&needle))
        })
        .collect();

    let number = version.as_number();
    let mut human = match detected {
        Some(_) => format!("キーボードの版: V{number}\n"),
        None => format!("キーボードに繋がっていないので、V{number} の番号です\n"),
    };
    for e in &found {
        human.push_str(&format!("{:<16} 0x{:04X}  {}\n", e.name, e.code, e.description));
    }
    if found.is_empty() {
        human.push_str("一致するキーコードはありません\n");
    }
    human.push_str("ここに無いキーは \"0x7E40\" のような 16 進で書けます。");
    let list: Vec<Value> = found
        .iter()
        .map(|e| {
            json!({
                "name": e.name,
                "code": e.code,
                "hex": format!("0x{:04X}", e.code),
                "description": e.description,
            })
        })
        .collect();
    ctx.emit(
        "keycodes",
        json!({"keycode_version": number, "from_keyboard": detected.is_some(), "keycodes": list}),
        &human,
    );
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use atelier_core::keycode_names::parse_keycode;

    #[test]
    fn every_listed_name_parses_back_and_has_a_description() {
        for version in [KeycodeVersion::V5, KeycodeVersion::V6] {
            for e in entries(version) {
                assert!(!e.description.is_empty(), "{}", e.name);
                let name = e.name.replace("(n)", "(0)");
                assert_eq!(parse_keycode(version, &name), Ok(e.code), "{name}");
            }
        }
    }
}
