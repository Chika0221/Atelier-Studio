//! キーマップの YAML（上位仕様 7.7.4 の `km.yaml`）。
//!
//! ```yaml
//! revision: 9f3c2a1e5b7d4c80   # 読んだ時点のキーマップ全体のハッシュ
//! layers:
//!   - index: 0
//!     keys:
//!       R1C4: KC_F             # R<row>C<col> は 0 始まりのマトリクス座標
//!       R2C1: "0x7E40"         # 知らないキーコードは 16 進のまま素通し
//! ```
//!
//! 書き出し（`export`）は順序と読みやすさのために手で組み立て、読み込み（`parse`）は `serde_norway` を使う。
//! `apply` は**書いたキーだけ**を見て、書かなかったキーは今の実機のまま（上位仕様 6.3 の原則3）。

use std::collections::{BTreeMap, BTreeSet};

use atelier_core::keycode::KeycodeVersion;
use atelier_core::keycode_names::{format_keycode, parse_keycode};
use atelier_ipc::message::{ApplyChange, KeymapResult};
use serde::de::{MapAccess, Visitor};
use serde::{Deserialize, Deserializer};

/// YAML 全体。
#[derive(Debug, Deserialize)]
pub struct Doc {
    #[serde(default)]
    pub revision: Option<String>,
    pub layers: Vec<LayerDoc>,
}

#[derive(Debug, Deserialize)]
pub struct LayerDoc {
    pub index: u8,
    /// 人とエージェントのための名前（読み飛ばす）。
    #[serde(default)]
    #[allow(dead_code)]
    pub name: Option<String>,
    /// 書かれた順の (座標, 値)。同じ座標が2回あっても後ろで上書きせず、全部残して [`plan_changes`] で確かめる。
    #[serde(default, deserialize_with = "entries")]
    pub keys: Vec<(String, Cell)>,
}

fn entries<'de, D: Deserializer<'de>>(d: D) -> Result<Vec<(String, Cell)>, D::Error> {
    struct Entries;
    impl<'de> Visitor<'de> for Entries {
        type Value = Vec<(String, Cell)>;

        fn expecting(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
            f.write_str("`R1C4: KC_F` の形の対応表")
        }

        fn visit_map<A: MapAccess<'de>>(self, mut map: A) -> Result<Self::Value, A::Error> {
            let mut out = Vec::new();
            while let Some(entry) = map.next_entry()? {
                out.push(entry);
            }
            Ok(out)
        }

        fn visit_unit<E: serde::de::Error>(self) -> Result<Self::Value, E> {
            Ok(Vec::new())
        }
    }
    d.deserialize_any(Entries)
}

/// キーの値。`KC_F` / `"0x7E40"` / 数値（YAML が `0x7E40` を整数に読んだ場合）。
#[derive(Debug, Deserialize)]
#[serde(untagged)]
pub enum Cell {
    Text(String),
    Number(u64),
}

/// `R1C4` を (1, 4) に。
pub fn parse_position(s: &str) -> Option<(u8, u8)> {
    let u = s.trim().to_ascii_uppercase();
    let rest = u.strip_prefix('R')?;
    let (r, c) = rest.split_once('C')?;
    Some((r.parse().ok()?, c.parse().ok()?))
}

pub fn position_name(row: u8, col: u8) -> String {
    format!("R{row}C{col}")
}

/// 実機の読み出し結果から YAML を書き出す（配列図にあるキーだけ）。
pub fn export(km: &KeymapResult) -> Result<String, String> {
    let version = version_of(km);
    let revision = km
        .revision
        .as_deref()
        .ok_or("デーモンが revision を返しませんでした（古いデーモンです）")?;
    let mut out = String::new();
    out.push_str("# atelier keymap export の出力。キーの座標は R<row>C<col>（0 始まりのマトリクス座標）。\n");
    out.push_str("# 書き換えたキーだけが apply で書かれます。知らないキーコードは \"0x7E40\" のような 16 進のまま残してください。\n");
    out.push_str(&format!("revision: {revision}\n"));
    out.push_str("layers:\n");
    for layer in 0..km.layers {
        out.push_str(&format!("  - index: {layer}\n    keys:\n"));
        // レイアウトオプションのある配列は、選択肢の違うキーが同じ座標を使う。1回だけ書く
        let mut written = BTreeSet::new();
        for k in &km.layout.keys {
            if !written.insert((k.row, k.col)) {
                continue;
            }
            let kc = km
                .keymap
                .get(layer as usize)
                .and_then(|l| l.get(k.row as usize))
                .and_then(|r| r.get(k.col as usize))
                .copied()
                .unwrap_or(0);
            out.push_str(&format!(
                "      {}: {}\n",
                position_name(k.row, k.col),
                scalar(&format_keycode(version, kc))
            ));
        }
    }
    Ok(out)
}

/// YAML の値として安全に書ける形に（`0x…` は文字列として残すために引用する）。
fn scalar(name: &str) -> String {
    let plain = name
        .chars()
        .all(|c| c.is_ascii_alphanumeric() || matches!(c, '_' | '(' | ')'))
        && !name.starts_with("0x");
    if plain {
        name.to_owned()
    } else {
        format!("\"{name}\"")
    }
}

pub fn version_of(km: &KeymapResult) -> KeycodeVersion {
    if km.keycode_version >= 6 {
        KeycodeVersion::V6
    } else {
        KeycodeVersion::V5
    }
}

/// YAML 文字列を読む。
pub fn parse(text: &str) -> Result<Doc, String> {
    serde_norway::from_str(text).map_err(|e| format!("YAML を読めません: {e}"))
}

/// YAML と実機の差分を `keymap.apply` の changes にする。
///
/// 書かれていないレイヤー・キーは触らない。配列図に無い座標・知らないキー名は理由つきのエラー。
pub fn plan_changes(doc: &Doc, km: &KeymapResult) -> Result<Vec<ApplyChange>, String> {
    let version = version_of(km);
    let mut seen_layers = BTreeSet::new();
    let mut out = Vec::new();
    for layer in &doc.layers {
        if layer.index >= km.layers {
            return Err(format!(
                "レイヤー {} はありません（このキーボードは {} レイヤー: 0〜{}）",
                layer.index,
                km.layers,
                km.layers - 1
            ));
        }
        if !seen_layers.insert(layer.index) {
            return Err(format!("レイヤー {} が2回書かれています", layer.index));
        }
        let mut seen_keys = BTreeMap::new();
        for (pos, cell) in &layer.keys {
            let (row, col) = parse_position(pos).ok_or_else(|| {
                format!(
                    "レイヤー {}: キーの座標 `{pos}` を読めません（`R1C4` の形で書きます）",
                    layer.index
                )
            })?;
            if !km.layout.keys.iter().any(|k| k.row == row && k.col == col) {
                return Err(format!(
                    "レイヤー {}: {pos} は配列図に無いキーです（`atelier keymap export` に出ている座標だけ使えます）",
                    layer.index
                ));
            }
            let keycode = match cell {
                Cell::Text(t) => {
                    parse_keycode(version, t).map_err(|e| format!("レイヤー {} {pos}: {e}", layer.index))?
                }
                Cell::Number(n) => u16::try_from(*n)
                    .map_err(|_| format!("レイヤー {} {pos}: {n} は 0〜65535 の範囲外です", layer.index))?,
            };
            // 同じ値の重複（以前の export が書いたもの）は1回にする。違う値はどちらか分からないので止める
            if let Some(first) = seen_keys.insert((row, col), keycode) {
                if first != keycode {
                    return Err(format!(
                        "レイヤー {}: {} が違う値で2回書かれています",
                        layer.index,
                        position_name(row, col)
                    ));
                }
                continue;
            }
            let current = km
                .keymap
                .get(layer.index as usize)
                .and_then(|l| l.get(row as usize))
                .and_then(|r| r.get(col as usize))
                .copied()
                .ok_or_else(|| format!("レイヤー {} {pos}: キーマップの範囲外です", layer.index))?;
            if current != keycode {
                out.push(ApplyChange {
                    layer: layer.index,
                    row,
                    col,
                    keycode,
                    expected: current,
                });
            }
        }
    }
    Ok(out)
}

/// 人が読む1行（`L0 R1C0  KC_LCTL → KC_SPC`）。
pub fn describe(version: KeycodeVersion, layer: u8, row: u8, col: u8, before: u16, after: u16) -> String {
    format!(
        "L{layer} {}  {} → {}",
        position_name(row, col),
        format_keycode(version, before),
        format_keycode(version, after)
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use atelier_ipc::message::{KeyDto, LayoutDto};

    fn key(row: u8, col: u8) -> KeyDto {
        KeyDto {
            row,
            col,
            x: f64::from(col),
            y: f64::from(row),
            w: 1.0,
            h: 1.0,
            r: 0.0,
            rx: 0.0,
            ry: 0.0,
            layout_index: None,
            layout_option: None,
        }
    }

    /// 2 レイヤー、1 行 3 列。layer0 = A, 0x7E40（知らないキー）, MO(1)
    fn km() -> KeymapResult {
        KeymapResult {
            layers: 2,
            rows: 1,
            cols: 3,
            keycode_version: 6,
            layout: LayoutDto {
                keys: vec![key(0, 0), key(0, 1), key(0, 2)],
                labels: vec![],
                choices: vec![],
            },
            keymap: vec![vec![vec![0x04, 0x7E40, 0x5221]], vec![vec![0x01, 0x01, 0x01]]],
            revision: Some("9f3c2a1e5b7d4c80".into()),
        }
    }

    #[test]
    fn export_then_parse_round_trips_without_changes() {
        let text = export(&km()).unwrap();
        assert!(text.contains("revision: 9f3c2a1e5b7d4c80"));
        assert!(text.contains("R0C0: KC_A"));
        assert!(text.contains("R0C1: \"0x7E40\""), "{text}");
        assert!(text.contains("R0C2: MO(1)"));
        let doc = parse(&text).unwrap();
        assert_eq!(doc.revision.as_deref(), Some("9f3c2a1e5b7d4c80"));
        assert_eq!(doc.layers.len(), 2);
        assert!(
            plan_changes(&doc, &km()).unwrap().is_empty(),
            "export したままなら差分は無い"
        );
    }

    #[test]
    fn edits_become_changes_and_untouched_keys_are_not_sent() {
        let text = "revision: x\nlayers:\n  - index: 0\n    keys:\n      R0C0: KC_B\n      r0c2: MO(1)\n  - index: 1\n    keys:\n      R0C1: 0x7E40\n";
        let changes = plan_changes(&parse(text).unwrap(), &km()).unwrap();
        assert_eq!(
            changes,
            vec![
                ApplyChange {
                    layer: 0,
                    row: 0,
                    col: 0,
                    keycode: 0x05,
                    expected: 0x04
                },
                // 数値の 0x7E40 も同じ値として読める
                ApplyChange {
                    layer: 1,
                    row: 0,
                    col: 1,
                    keycode: 0x7E40,
                    expected: 0x01
                },
            ]
        );
    }

    #[test]
    fn layout_options_do_not_repeat_positions() {
        let mut k = km();
        k.layout.keys.insert(1, key(0, 0));
        k.layout.keys.push(key(0, 2));
        let text = export(&k).unwrap();
        let positions: Vec<&str> = text
            .lines()
            .filter_map(|l| l.trim().split_once(": ").map(|(k, _)| k))
            .filter(|k| parse_position(k).is_some())
            .collect();
        // 順序は最初に出た順。レイヤーごとに1回ずつ
        assert_eq!(positions, ["R0C0", "R0C1", "R0C2", "R0C0", "R0C1", "R0C2"]);
    }

    #[test]
    fn duplicated_positions_must_agree() {
        let plan = |keys: &str| {
            let text = format!("layers:\n  - index: 0\n    keys:\n{keys}");
            plan_changes(&parse(&text).unwrap(), &km())
        };
        // 同じ値なら1件にする（以前の export は重複した行を書いた）
        let same = plan("      R0C0: KC_B\n      R0C0: KC_B\n      r0c0: B\n").unwrap();
        assert_eq!(same.len(), 1);
        for keys in [
            "      R0C0: KC_B\n      R0C0: KC_A\n",
            "      R0C0: KC_A\n      r0c0: KC_B\n",
        ] {
            assert!(plan(keys).unwrap_err().contains("2回"), "{keys}");
        }
        assert!(
            parse("layers:\n  - index: 0\n    keys:\n").unwrap().layers[0]
                .keys
                .is_empty()
        );
    }

    #[test]
    fn errors_say_what_is_wrong() {
        let bad = |t: &str| plan_changes(&parse(t).unwrap(), &km()).unwrap_err();
        assert!(bad("layers:\n  - index: 5\n").contains("レイヤー 5 はありません"));
        assert!(bad("layers:\n  - index: 0\n    keys:\n      R9C9: KC_A\n").contains("配列図に無い"));
        assert!(bad("layers:\n  - index: 0\n    keys:\n      X: KC_A\n").contains("読めません"));
        assert!(
            bad("layers:\n  - index: 0\n    keys:\n      R0C0: KC_NOPE\n").contains("知らないキーコード")
        );
        assert!(bad("layers:\n  - index: 0\n  - index: 0\n").contains("2回"));
        assert!(parse("layers: [").unwrap_err().contains("YAML"));
    }

    #[test]
    fn hex_values_survive_export_even_for_all_unknown_codes() {
        let mut k = km();
        k.keymap[0][0][1] = 0x1234;
        let text = export(&k).unwrap();
        let doc = parse(&text).unwrap();
        assert!(plan_changes(&doc, &k).unwrap().is_empty());
    }
}
