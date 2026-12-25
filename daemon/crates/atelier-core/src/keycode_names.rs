//! キーコードの名前（CLI の YAML 用）。数値 ⇔ `KC_A` のような QMK 風の名前。
//!
//! GUI の名前表は Dart 側（`lib/core/keyboard/keycodes.dart`）が持つ。ここは CLI が YAML に書くための
//! **控えめな表**で、基本キー・修飾・レイヤー切り替え・押すと危ないキーだけを持つ。
//! 知らない番号は `0x7E40` のような 16 進のまま素通しする（上位仕様 6.3 の原則3「解釈できないキーコードを壊さない」）。

use crate::keycode::KeycodeVersion;

/// 基本キー（HID usage）の名前。QMK の `KC_` を除いた短い名前。
const BASIC: &[(u16, &str)] = &[
    (0x00, "NO"),
    (0x01, "TRNS"),
    (0x28, "ENT"),
    (0x29, "ESC"),
    (0x2A, "BSPC"),
    (0x2B, "TAB"),
    (0x2C, "SPC"),
    (0x2D, "MINS"),
    (0x2E, "EQL"),
    (0x2F, "LBRC"),
    (0x30, "RBRC"),
    (0x31, "BSLS"),
    (0x33, "SCLN"),
    (0x34, "QUOT"),
    (0x35, "GRV"),
    (0x36, "COMM"),
    (0x37, "DOT"),
    (0x38, "SLSH"),
    (0x39, "CAPS"),
    (0x46, "PSCR"),
    (0x47, "SCRL"),
    (0x48, "PAUS"),
    (0x49, "INS"),
    (0x4A, "HOME"),
    (0x4B, "PGUP"),
    (0x4C, "DEL"),
    (0x4D, "END"),
    (0x4E, "PGDN"),
    (0x4F, "RGHT"),
    (0x50, "LEFT"),
    (0x51, "DOWN"),
    (0x52, "UP"),
    (0x65, "APP"),
    // メディア・システム（GUI の `keycodes.dart` の media 分類と同じ名前）
    (0xA5, "PWR"),
    (0xA6, "SLEP"),
    (0xA7, "WAKE"),
    (0xA8, "MUTE"),
    (0xA9, "VOLU"),
    (0xAA, "VOLD"),
    (0xAB, "MNXT"),
    (0xAC, "MPRV"),
    (0xAD, "MSTP"),
    (0xAE, "MPLY"),
    (0xAF, "MSEL"),
    (0xB0, "EJCT"),
    (0xB1, "MAIL"),
    (0xB2, "CALC"),
    (0xB3, "MYCM"),
    (0xB4, "WSCH"),
    (0xB5, "WHOM"),
    (0xB6, "WBAK"),
    (0xB7, "WFWD"),
    (0xB8, "WSTP"),
    (0xB9, "WREF"),
    (0xBA, "WFAV"),
    (0xBB, "MFFD"),
    (0xBC, "MRWD"),
    (0xBD, "BRIU"),
    (0xBE, "BRID"),
    (0xE0, "LCTL"),
    (0xE1, "LSFT"),
    (0xE2, "LALT"),
    (0xE3, "LGUI"),
    (0xE4, "RCTL"),
    (0xE5, "RSFT"),
    (0xE6, "RALT"),
    (0xE7, "RGUI"),
];

/// レイヤーを切り替えるキーの種類。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LayerOp {
    To,
    Momentary,
    Default,
    Toggle,
    OneShot,
    TapToggle,
}

const LAYER_OPS: &[(LayerOp, &str)] = &[
    (LayerOp::To, "TO"),
    (LayerOp::Momentary, "MO"),
    (LayerOp::Default, "DF"),
    (LayerOp::Toggle, "TG"),
    (LayerOp::OneShot, "OSL"),
    (LayerOp::TapToggle, "TT"),
];

/// レイヤー番号の幅（`TO(n)` は基点 + n。n は 0〜31）。
const LAYER_WIDTH: u16 = 0x20;

fn layer_base(version: KeycodeVersion, op: LayerOp) -> u16 {
    match (version, op) {
        (KeycodeVersion::V6, LayerOp::To) => 0x5200,
        (KeycodeVersion::V6, LayerOp::Momentary) => 0x5220,
        (KeycodeVersion::V6, LayerOp::Default) => 0x5240,
        (KeycodeVersion::V6, LayerOp::Toggle) => 0x5260,
        (KeycodeVersion::V6, LayerOp::OneShot) => 0x5280,
        (KeycodeVersion::V6, LayerOp::TapToggle) => 0x52C0,
        (KeycodeVersion::V5, LayerOp::To) => 0x5000,
        (KeycodeVersion::V5, LayerOp::Momentary) => 0x5100,
        (KeycodeVersion::V5, LayerOp::Default) => 0x5200,
        (KeycodeVersion::V5, LayerOp::Toggle) => 0x5300,
        (KeycodeVersion::V5, LayerOp::OneShot) => 0x5400,
        (KeycodeVersion::V5, LayerOp::TapToggle) => 0x5800,
    }
}

/// `TO(n)` / `MO(n)` などなら (種類, レイヤー番号)。
pub fn layer_key(version: KeycodeVersion, keycode: u16) -> Option<(LayerOp, u8)> {
    LAYER_OPS.iter().find_map(|&(op, _)| {
        let base = layer_base(version, op);
        (base..base + LAYER_WIDTH)
            .contains(&keycode)
            .then(|| (op, (keycode - base) as u8))
    })
}

/// `TO(n)` などのキーコードを作る。
pub fn make_layer_key(version: KeycodeVersion, op: LayerOp, layer: u8) -> u16 {
    layer_base(version, op) + u16::from(layer)
}

/// 押すとキーボードが使えなくなる（かもしれない）キーコード（上位仕様 G4）と名前。
///
/// `QK_BOOT` は GUI も書かせない（`keycode::is_forbidden`）。`QK_REBOOT`・`QK_CLEAR_EEPROM` は
/// CLI・エージェントからだけ止める。番号は QMK の `quantum/keycodes.h`（v6）に合わせ、v5 は同じ並びの
/// 先頭（`0x5C00`〜）で置いている（v5 の並びは実機で未確認）。
pub fn dangerous_keycodes(version: KeycodeVersion) -> [(u16, &'static str); 3] {
    let boot = version.qk_boot();
    [
        (boot, "QK_BOOT"),
        (boot + 1, "QK_REBOOT"),
        (boot + 3, "QK_CLEAR_EEPROM"),
    ]
}

/// キーコードの名前。知らない番号は `0x7E40` 形式の 16 進。
pub fn format_keycode(version: KeycodeVersion, keycode: u16) -> String {
    if let Some((_, name)) = dangerous_keycodes(version).iter().find(|(k, _)| *k == keycode) {
        return (*name).to_owned();
    }
    if let Some((op, layer)) = layer_key(version, keycode) {
        let name = LAYER_OPS.iter().find(|(o, _)| *o == op).map_or("", |(_, n)| n);
        return format!("{name}({layer})");
    }
    match keycode {
        0x04..=0x1D => format!("KC_{}", (b'A' + (keycode - 0x04) as u8) as char),
        0x1E..=0x26 => format!("KC_{}", keycode - 0x1E + 1),
        0x27 => "KC_0".into(),
        0x3A..=0x45 => format!("KC_F{}", keycode - 0x3A + 1),
        _ => match BASIC.iter().find(|(k, _)| *k == keycode) {
            Some((_, name)) => format!("KC_{name}"),
            None => format!("0x{keycode:04X}"),
        },
    }
}

/// 名前（または `0x....` / 10 進の数）からキーコードを求める。大文字小文字は問わない。
pub fn parse_keycode(version: KeycodeVersion, text: &str) -> Result<u16, String> {
    let t = text.trim();
    if t.is_empty() {
        return Err("キーコードが空です".into());
    }
    let upper = t.to_ascii_uppercase();
    if let Some(hex) = upper.strip_prefix("0X") {
        return u16::from_str_radix(hex, 16).map_err(|_| format!("16 進として読めません: {t}"));
    }
    if upper.bytes().all(|b| b.is_ascii_digit()) {
        return upper
            .parse::<u16>()
            .map_err(|_| format!("0〜65535 の範囲外です: {t}"));
    }
    if let Some((k, _)) = dangerous_keycodes(version).iter().find(|(_, n)| *n == upper) {
        return Ok(*k);
    }
    // TO(1) / MO(2) ...
    if let Some(open) = upper.find('(')
        && upper.ends_with(')')
    {
        let (head, arg) = (&upper[..open], &upper[open + 1..upper.len() - 1]);
        if let Some((op, _)) = LAYER_OPS.iter().find(|(_, n)| *n == head) {
            let layer: u8 = arg
                .trim()
                .parse()
                .ok()
                .filter(|&n| u16::from(n) < LAYER_WIDTH)
                .ok_or_else(|| format!("レイヤー番号は 0〜31 です: {t}"))?;
            return Ok(make_layer_key(version, *op, layer));
        }
    }
    let name = upper.strip_prefix("KC_").unwrap_or(&upper);
    let mut chars = name.chars();
    match (chars.next(), chars.next()) {
        (Some(c @ 'A'..='Z'), None) => return Ok(0x04 + (c as u16 - 'A' as u16)),
        (Some(c @ '1'..='9'), None) => return Ok(0x1E + (c as u16 - '1' as u16)),
        (Some('0'), None) => return Ok(0x27),
        _ => {}
    }
    if let Some(n) = name.strip_prefix('F').and_then(|n| n.parse::<u16>().ok())
        && (1..=12).contains(&n)
    {
        return Ok(0x3A + n - 1);
    }
    BASIC
        .iter()
        .find(|(_, n)| *n == name)
        .map(|(k, _)| *k)
        .ok_or_else(|| format!("知らないキーコードです: {t}（`0x1234` のように 16 進でも書けます）"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use KeycodeVersion::{V5, V6};

    #[test]
    fn names_round_trip() {
        for v in [V5, V6] {
            for kc in (0x00..=0xFFu16).chain([0x5220, 0x5200, 0x5000, 0x5100, 0x5C00, 0x7C00, 0x7C03, 0x7E40])
            {
                let name = format_keycode(v, kc);
                assert_eq!(parse_keycode(v, &name), Ok(kc), "{v:?} {kc:#06x} {name}");
            }
        }
    }

    /// GUI の名前表（`lib/core/keyboard/keycodes.dart`）の media 分類と同じ名前を書き出す。
    #[test]
    fn media_names_match_the_gui_table() {
        let dart = include_str!("../../../../lib/core/keyboard/keycodes.dart");
        let gui: Vec<(u16, &str)> = dart
            .split("KeycodeEntry(0x")
            .skip(1)
            .filter_map(|e| {
                let entry = e.split("),").next()?;
                let (code, rest) = entry.split_once(", '")?;
                let name = rest.split('\'').next()?;
                entry
                    .ends_with("_md")
                    .then(|| (u16::from_str_radix(code, 16).unwrap(), name))
            })
            .collect();
        assert_eq!(gui.len(), 0xBE - 0xA5 + 1);
        for (code, name) in gui {
            assert_eq!(format_keycode(V6, code), name);
            assert_eq!(parse_keycode(V5, name), Ok(code));
        }
    }

    #[test]
    fn known_names() {
        assert_eq!(format_keycode(V6, 0x09), "KC_F");
        assert_eq!(format_keycode(V6, 0x27), "KC_0");
        assert_eq!(format_keycode(V6, 0x5221), "MO(1)");
        assert_eq!(format_keycode(V5, 0x5101), "MO(1)");
        assert_eq!(format_keycode(V6, 0x7C00), "QK_BOOT");
        assert_eq!(format_keycode(V6, 0x7E40), "0x7E40");
        assert_eq!(parse_keycode(V6, "kc_f"), Ok(0x09));
        assert_eq!(parse_keycode(V6, "F"), Ok(0x09));
        assert_eq!(parse_keycode(V6, "0x7e40"), Ok(0x7E40));
        assert!(parse_keycode(V6, "KC_NOPE").is_err());
        assert!(parse_keycode(V6, "TO(99)").is_err());
    }
}
