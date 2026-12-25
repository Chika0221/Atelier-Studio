//! 配列図のキーの並べ方（GUI の `lib/core/keyboard/keyboard_geometry.dart` と同じ考え方）。単位は KLE の 1u。

use std::collections::HashMap;

use atelier_ipc::message::{KeyDto, LayoutDto};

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
    /// 回転した後の中心。
    pub cx: f64,
    pub cy: f64,
}

/// 外接矩形（左・上・右・下）と回転後の中心。
fn bounds(k: &KeyDto) -> ([f64; 4], (f64, f64)) {
    let (sin, cos) = k.r.to_radians().sin_cos();
    let turn = |x: f64, y: f64| {
        let (dx, dy) = (x - k.rx, y - k.ry);
        (k.rx + dx * cos - dy * sin, k.ry + dx * sin + dy * cos)
    };
    let mut b = [f64::INFINITY, f64::INFINITY, f64::NEG_INFINITY, f64::NEG_INFINITY];
    for (x, y) in [(0.0, 0.0), (k.w, 0.0), (0.0, k.h), (k.w, k.h)] {
        let (x, y) = turn(k.x + x, k.y + y);
        b = [b[0].min(x), b[1].min(y), b[2].max(x), b[3].max(y)];
    }
    (b, turn(k.x + k.w / 2.0, k.y + k.h / 2.0))
}

/// 今のレイアウトオプションで見えるキーを、全体の左上が (0, 0) になるように並べる。
///
/// 選ばれた選択肢のキー群は、選択肢 0 のキー群の左上に寄せる（KLE では離れた場所に描かれている）。
pub fn place_keys(layout: &LayoutDto) -> Vec<PlacedKey> {
    let mut origin: HashMap<(u32, u32), (f64, f64)> = HashMap::new();
    for k in &layout.keys {
        if let Some(index) = k.layout_index {
            let (b, _) = bounds(k);
            let o = origin
                .entry((index, k.layout_option.unwrap_or(0)))
                .or_insert((b[0], b[1]));
            *o = (o.0.min(b[0]), o.1.min(b[1]));
        }
    }

    let mut placed: Vec<(PlacedKey, [f64; 4])> = Vec::new();
    for k in &layout.keys {
        let (mut dx, mut dy) = (0.0, 0.0);
        if let Some(index) = k.layout_index {
            let option = k.layout_option.unwrap_or(0);
            if option != layout.choices.get(index as usize).copied().unwrap_or(0) {
                continue;
            }
            if let (Some(own), Some(base)) = (origin.get(&(index, option)), origin.get(&(index, 0))) {
                (dx, dy) = (own.0 - base.0, own.1 - base.1);
            }
        }
        let (b, (cx, cy)) = bounds(k);
        placed.push((
            PlacedKey {
                row: k.row,
                col: k.col,
                x: k.x - dx,
                y: k.y - dy,
                w: k.w,
                h: k.h,
                r: k.r,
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
            k.cx -= left;
            k.y -= top;
            k.cy -= top;
            k
        })
        .collect()
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    pub(crate) fn key(row: u8, col: u8, x: f64, y: f64) -> KeyDto {
        KeyDto {
            row,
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
        let option = |mut k: KeyDto, o| {
            k.layout_index = Some(0);
            k.layout_option = Some(o);
            k
        };
        let layout = LayoutDto {
            keys: vec![
                key(0, 0, 1.0, 1.0),
                option(key(0, 1, 2.0, 1.0), 0),
                option(key(0, 1, 2.0, 5.0), 1),
            ],
            labels: vec![],
            choices: vec![1],
        };
        let placed = place_keys(&layout);
        let got: Vec<_> = placed.iter().map(|k| (k.col, k.x, k.y)).collect();
        assert_eq!(got, [(0, 0.0, 0.0), (1, 1.0, 0.0)]);
    }

    #[test]
    fn rotation_moves_the_center() {
        let mut k = key(0, 0, 2.0, 0.0);
        k.r = 90.0;
        let placed = place_keys(&LayoutDto {
            keys: vec![k],
            labels: vec![],
            choices: vec![],
        });
        assert!((placed[0].cx - 0.5).abs() < 1e-9 && (placed[0].cy - 0.5).abs() < 1e-9);
    }
}
