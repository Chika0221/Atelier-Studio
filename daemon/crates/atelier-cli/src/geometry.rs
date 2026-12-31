//! IPC の配列定義を、配列図に並べる形にする。並べ方は [`atelier_core::geometry`]。

use atelier_core::layout::LayoutKey;
use atelier_ipc::message::{KeyDto, LayoutDto};

pub use atelier_core::geometry::PlacedKey;

fn layout_key(k: &KeyDto) -> LayoutKey {
    LayoutKey {
        row: k.row,
        col: k.col,
        x: k.x,
        y: k.y,
        w: k.w,
        h: k.h,
        r: k.r,
        rx: k.rx,
        ry: k.ry,
        layout_index: k.layout_index,
        layout_option: k.layout_option,
    }
}

/// 今のレイアウトオプションで見えるキーを、全体の左上が (0, 0) になるように並べる。
pub fn place_keys(layout: &LayoutDto) -> Vec<PlacedKey> {
    let keys: Vec<LayoutKey> = layout.keys.iter().map(layout_key).collect();
    atelier_core::geometry::place_keys(&keys, &layout.choices)
}

#[cfg(test)]
pub(crate) mod tests {
    use atelier_ipc::message::KeyDto;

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
}
