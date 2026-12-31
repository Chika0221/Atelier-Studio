//! 配列図のキーの並べ方（GUI の `lib/core/keyboard/keyboard_geometry.dart` と同じ規則）。単位は KLE の 1u。

use std::collections::HashMap;

use crate::layout::LayoutKey;

/// 画面に並べるキー1個（レイアウトオプションの寄せを済ませた位置）。
#[derive(Debug, Clone, PartialEq)]
pub struct PlacedKey {
    pub row: u8,
    pub col: u8,
    /// 回転する前の左上。
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
    /// 回転角（度、時計回り）。
    pub r: f64,
    /// 回転の中心（寄せた分も動かしたもの）。
    pub rx: f64,
    pub ry: f64,
    /// 回転した後の中心。
    pub cx: f64,
    pub cy: f64,
}

/// 点 `(x, y)` を `(rx, ry)` のまわりに `r` 度（時計回り）回す。
fn turn((x, y): (f64, f64), r: f64, (rx, ry): (f64, f64)) -> (f64, f64) {
    let (sin, cos) = r.to_radians().sin_cos();
    let (dx, dy) = (x - rx, y - ry);
    (rx + dx * cos - dy * sin, ry + dx * sin + dy * cos)
}

/// 回転後の外接矩形（左・上・右・下）。
#[allow(clippy::too_many_arguments)]
pub fn bounds(x: f64, y: f64, w: f64, h: f64, r: f64, rx: f64, ry: f64) -> [f64; 4] {
    let mut b = [f64::INFINITY, f64::INFINITY, f64::NEG_INFINITY, f64::NEG_INFINITY];
    for corner in [(x, y), (x + w, y), (x, y + h), (x + w, y + h)] {
        let (x, y) = turn(corner, r, (rx, ry));
        b = [b[0].min(x), b[1].min(y), b[2].max(x), b[3].max(y)];
    }
    b
}

fn key_bounds(k: &LayoutKey) -> [f64; 4] {
    bounds(k.x, k.y, k.w, k.h, k.r, k.rx, k.ry)
}

/// 今のレイアウトオプションで見えるキーを、全体の左上が (0, 0) になるように並べる。
///
/// 選ばれた選択肢のキー群は、選択肢 0 のキー群の左上に寄せる（KLE では離れた場所に描かれている）。
/// `choices` に無いオプションは選択肢 0 とみなす。
pub fn place_keys(keys: &[LayoutKey], choices: &[u32]) -> Vec<PlacedKey> {
    let mut origin: HashMap<(u32, u32), (f64, f64)> = HashMap::new();
    for k in keys {
        if let Some(index) = k.layout_index {
            let b = key_bounds(k);
            let o = origin
                .entry((index, k.layout_option.unwrap_or(0)))
                .or_insert((b[0], b[1]));
            *o = (o.0.min(b[0]), o.1.min(b[1]));
        }
    }

    let mut placed: Vec<(PlacedKey, [f64; 4])> = Vec::new();
    for k in keys {
        let (mut dx, mut dy) = (0.0, 0.0);
        if let Some(index) = k.layout_index {
            let option = k.layout_option.unwrap_or(0);
            if option != choices.get(index as usize).copied().unwrap_or(0) {
                continue;
            }
            if let (Some(own), Some(base)) = (origin.get(&(index, option)), origin.get(&(index, 0))) {
                (dx, dy) = (own.0 - base.0, own.1 - base.1);
            }
        }
        let b = key_bounds(k);
        let (cx, cy) = turn((k.x + k.w / 2.0, k.y + k.h / 2.0), k.r, (k.rx, k.ry));
        placed.push((
            PlacedKey {
                row: k.row,
                col: k.col,
                x: k.x - dx,
                y: k.y - dy,
                w: k.w,
                h: k.h,
                r: k.r,
                rx: k.rx - dx,
                ry: k.ry - dy,
                cx: cx - dx,
                cy: cy - dy,
            },
            [b[0] - dx, b[1] - dy, b[2] - dx, b[3] - dy],
        ));
    }

    let left = placed.iter().map(|(_, b)| b[0]).fold(f64::INFINITY, f64::min);
    let top = placed.iter().map(|(_, b)| b[1]).fold(f64::INFINITY, f64::min);
    placed
        .into_iter()
        .map(|(mut k, _)| {
            k.x -= left;
            k.rx -= left;
            k.cx -= left;
            k.y -= top;
            k.ry -= top;
            k.cy -= top;
            k
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn key(col: u8, x: f64, y: f64) -> LayoutKey {
        LayoutKey {
            row: 0,
            col,
            x,
            y,
            w: 1.0,
            h: 1.0,
            r: 0.0,
            rx: 0.0,
            ry: 0.0,
            layout_index: None,
            layout_option: None,
        }
    }

    #[test]
    fn chosen_layout_option_moves_to_the_place_of_option_0() {
        let option = |mut k: LayoutKey, o| {
            k.layout_index = Some(0);
            k.layout_option = Some(o);
            k
        };
        let keys = [
            key(0, 1.0, 1.0),
            option(key(1, 2.0, 1.0), 0),
            option(key(2, 2.0, 5.0), 1),
        ];
        let got = |choices: &[u32]| -> Vec<_> {
            place_keys(&keys, choices)
                .iter()
                .map(|k| (k.col, k.x, k.y))
                .collect()
        };
        assert_eq!(got(&[1]), [(0, 0.0, 0.0), (2, 1.0, 0.0)]);
        assert_eq!(got(&[]), [(0, 0.0, 0.0), (1, 1.0, 0.0)]);
    }

    #[test]
    fn rotation_moves_the_center_and_keeps_the_pivot_consistent() {
        let mut k = key(0, 2.0, 0.0);
        k.r = 90.0;
        let p = &place_keys(&[k], &[])[0];
        assert!((p.cx - 0.5).abs() < 1e-9 && (p.cy - 0.5).abs() < 1e-9);
        // 並べた後の値だけで描いても、左上が (0, 0) になる
        let b = bounds(p.x, p.y, p.w, p.h, p.r, p.rx, p.ry);
        assert!(b[0].abs() < 1e-9 && b[1].abs() < 1e-9, "{b:?}");
    }
}
