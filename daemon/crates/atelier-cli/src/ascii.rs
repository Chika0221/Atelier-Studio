//! 配列図の ASCII 表示（`atelier keymap show`）。
//!
//! 横は 1u = 6 文字（1u のキーは `[ABCD]`）、縦は 0.5u = 1 行（段ずれが見える）で、キーの中心の行に置く。
//! 回転したキーは傾けずに回転後の中心に置く。丸めや回転で同じ場所に来たキーは右にずらすので、重ならない。

use std::collections::BTreeMap;

use atelier_core::keycode::KeycodeVersion;
use atelier_core::keycode_names::{format_keycode, layer_key};

use crate::geometry::PlacedKey;

const COLS_PER_U: f64 = 6.0;
const LINES_PER_U: f64 = 2.0;
const MIN_WIDTH: i64 = 6;

/// 図の中に書く短い名前。`KC_` は省き、透過は `__`、何もしないキーは `XX`。
pub fn short_name(version: KeycodeVersion, keycode: u16) -> String {
    match keycode {
        0x0000 => return "XX".into(),
        0x0001 => return "__".into(),
        _ => {}
    }
    let name = format_keycode(version, keycode);
    if layer_key(version, keycode).is_some() {
        return name.replace(['(', ')'], "");
    }
    name.strip_prefix("KC_").map(str::to_owned).unwrap_or(name)
}

/// 1レイヤー分の図と、枠に入らなかった名前の一覧（`*1` → `0x7E40`）。
#[derive(Debug, PartialEq)]
pub struct Drawing {
    pub text: String,
    pub legend: Vec<(String, String)>,
}

struct Cell {
    start: i64,
    width: i64,
    keycode: u16,
}

/// `keycode_of` は (row, col) の値を返す。
pub fn draw(version: KeycodeVersion, keys: &[PlacedKey], keycode_of: impl Fn(u8, u8) -> u16) -> Drawing {
    // `BTreeMap` はキー（行番号）の順に並ぶので、そのまま上から描ける
    let mut lines: BTreeMap<i64, Vec<Cell>> = BTreeMap::new();
    for k in keys {
        let start = ((k.cx - k.w / 2.0) * COLS_PER_U).round() as i64;
        let end = ((k.cx + k.w / 2.0) * COLS_PER_U).round() as i64;
        let line = ((k.cy - 0.5) * LINES_PER_U).round() as i64;
        lines.entry(line).or_default().push(Cell {
            start: start.max(0),
            width: (end - start).max(MIN_WIDTH),
            keycode: keycode_of(k.row, k.col),
        });
    }

    let mut legend: Vec<(String, String)> = Vec::new();
    let mut text = String::new();
    for cells in lines.values_mut() {
        cells.sort_by_key(|c| c.start);
        let mut line = String::new();
        let mut end = 0;
        for c in cells {
            let start = c.start.max(end);
            let inner = (c.width - 2) as usize;
            let mut label = short_name(version, c.keycode);
            if label.len() > inner {
                let full = format_keycode(version, c.keycode);
                label = match legend.iter().find(|(_, name)| *name == full) {
                    Some((mark, _)) => mark.clone(),
                    None => {
                        let mark = format!("*{}", legend.len() + 1);
                        legend.push((mark.clone(), full));
                        mark
                    }
                };
            }
            line.push_str(&" ".repeat((start - end) as usize));
            line.push_str(&format!("[{label:^inner$}]"));
            end = start + c.width;
        }
        text.push_str(&line);
        text.push('\n');
    }
    Drawing { text, legend }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::geometry::{place_keys, tests::key};
    use atelier_ipc::message::{KeyDto, LayoutDto};

    fn render(keys: Vec<KeyDto>, code: u16) -> Drawing {
        let layout = LayoutDto {
            keys,
            labels: vec![],
            choices: vec![],
        };
        draw(KeycodeVersion::V6, &place_keys(&layout), |_, _| code)
    }

    fn cells(d: &Drawing) -> usize {
        d.text.matches('[').count()
    }

    /// 枠が入れ子にも欠けにもならない（= 重なっていない）。
    fn assert_no_overlap(d: &Drawing) {
        for line in d.text.lines() {
            let mut open = false;
            for c in line.chars() {
                match c {
                    '[' => {
                        assert!(!open, "{line}");
                        open = true;
                    }
                    ']' => {
                        assert!(open, "{line}");
                        open = false;
                    }
                    ' ' => {}
                    _ => assert!(open, "{line}"),
                }
            }
            assert!(!open, "{line}");
        }
    }

    #[test]
    fn widths_stagger_and_split_gap_follow_the_layout() {
        let mut wide = key(0, 0, 0.0, 0.0);
        wide.w = 1.5;
        let d = render(vec![wide, key(0, 1, 1.5, 0.25), key(0, 2, 4.0, 0.0)], 0x04);
        assert_eq!(d.text, "[   A   ]               [ A  ]\n         [ A  ]\n");
        assert!(d.legend.is_empty());
    }

    #[test]
    fn long_names_become_marks_with_a_legend() {
        let d = render(vec![key(0, 0, 0.0, 0.0), key(0, 1, 1.0, 0.0)], 0x7E40);
        assert_eq!(d.text, "[ *1 ][ *1 ]\n");
        assert_eq!(d.legend, [("*1".to_owned(), "0x7E40".to_owned())]);
    }

    #[test]
    fn overlapping_narrow_and_rotated_keys_are_pushed_apart() {
        let mut keys = Vec::new();
        for i in 0..6u8 {
            // 回転した親指キー
            let mut k = key(0, i, 4.0 + f64::from(i), 1.0);
            (k.r, k.rx, k.ry) = (25.0, 4.0, 1.0);
            keys.push(k);
            // 同じ場所のキーと、1u より狭いキー
            keys.push(key(1, i, 0.0, 0.0));
            let mut narrow = key(2, i, f64::from(i) * 0.5, 2.0);
            narrow.w = 0.5;
            keys.push(narrow);
        }
        let n = keys.len();
        let d = render(keys, 0x5223);
        assert_eq!(cells(&d), n);
        assert_no_overlap(&d);
    }

    #[test]
    fn short_names() {
        let v = KeycodeVersion::V6;
        assert_eq!(short_name(v, 0x00), "XX");
        assert_eq!(short_name(v, 0x01), "__");
        assert_eq!(short_name(v, 0x2A), "BSPC");
        assert_eq!(short_name(v, 0x5223), "MO3");
        assert_eq!(short_name(v, 0x7C03), "QK_CLEAR_EEPROM");
    }
}
