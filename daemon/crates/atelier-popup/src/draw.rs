//! cairo での描画（カードの地・アイコン・配列図）。

use atelier_core::popup::PopupKey;
use gtk4::{cairo, gsk};

use crate::content::{self, Diagram, Palette};
use crate::motion;

/// 配列図のまわりの余白（波の光がはみ出す分）。
pub const GLOW: f64 = 5.0;
/// カードの角の丸み。
const CARD_RADIUS: f64 = 27.0;

fn source(cr: &cairo::Context, color: u32, alpha: f64) {
    let channel = |shift: u32| f64::from((color >> shift) & 0xFF) / 255.0;
    cr.set_source_rgba(channel(16), channel(8), channel(0), alpha);
}

/// `from` から `to` へ `amount`（0〜1）だけ寄せた色。
fn mix(from: u32, to: u32, amount: f64) -> u32 {
    [16, 8, 0].into_iter().fold(0, |out, shift| {
        let (a, b) = (f64::from((from >> shift) & 0xFF), f64::from((to >> shift) & 0xFF));
        out | ((a + (b - a) * amount).round() as u32) << shift
    })
}

fn rounded(cr: &cairo::Context, x: f64, y: f64, w: f64, h: f64, radius: f64) {
    use std::f64::consts::{FRAC_PI_2, PI};
    let r = radius.min(w / 2.0).min(h / 2.0).max(0.0);
    cr.new_sub_path();
    cr.arc(x + w - r, y + r, r, -FRAC_PI_2, 0.0);
    cr.arc(x + w - r, y + h - r, r, 0.0, FRAC_PI_2);
    cr.arc(x + r, y + h - r, r, FRAC_PI_2, PI);
    cr.arc(x + r, y + r, r, PI, PI + FRAC_PI_2);
    cr.close_path();
}

// cairo の失敗は、その部分が出ないだけなので無視する

/// カードの地と枠。
pub fn card(cr: &cairo::Context, width: f64, height: f64, palette: &Palette) {
    rounded(cr, 0.5, 0.5, width - 1.0, height - 1.0, CARD_RADIUS);
    source(cr, palette.card, 1.0);
    let _ = cr.fill_preserve();
    source(cr, palette.border, 1.0);
    cr.set_line_width(1.0);
    let _ = cr.stroke();
}

/// 24×24 の線のアイコン。
pub fn icon(cr: &cairo::Context, svg: &str, size: f64, color: u32) {
    cr.scale(size / 24.0, size / 24.0);
    source(cr, color, 1.0);
    cr.set_line_width(2.0);
    cr.set_line_cap(cairo::LineCap::Round);
    cr.set_line_join(cairo::LineJoin::Round);
    for data in content::path_data(svg) {
        if let Ok(path) = gsk::Path::parse(data) {
            path.to_cairo(cr);
        }
    }
    let _ = cr.stroke();
}

/// キー1個の輪郭（回転込み）を、周りを `grow` px 広げて作る。`grow` が負なら縮める。
fn key_path(cr: &cairo::Context, k: &PopupKey, unit: f64, grow: f64) {
    let _ = cr.save();
    cr.translate(k.rx * unit, k.ry * unit);
    cr.rotate(k.r.to_radians());
    cr.translate(-k.rx * unit, -k.ry * unit);
    rounded(
        cr,
        k.x * unit - grow,
        k.y * unit - grow,
        k.w * unit + grow * 2.0,
        k.h * unit + grow * 2.0,
        unit * 0.2 + grow,
    );
    let _ = cr.restore();
}

/// 配列図。`wave_time` は波が始まってからの秒数（波が無ければ `None`）。
pub fn diagram(
    cr: &cairo::Context,
    diagram: &Diagram,
    distances: &[f64],
    wave_time: Option<f64>,
    palette: &Palette,
) {
    let unit = diagram.unit;
    // 隣のキーとの隙間の半分
    let inset = (unit * 0.06).max(0.6);
    cr.translate(GLOW, GLOW);
    for (key, distance) in diagram.keys.iter().zip(distances) {
        let light = wave_time.map_or(0.0, |t| motion::wave(t, *distance));
        if light > 0.0 {
            // 外側ほど薄い2重の光
            for (grow, alpha) in [(3.5, 0.18), (1.5, 0.32)] {
                key_path(cr, key, unit, grow);
                source(cr, palette.accent, alpha * light);
                let _ = cr.fill();
            }
        }
        key_path(cr, key, unit, -inset);
        source(cr, mix(palette.key, palette.accent, light), 1.0);
        let _ = cr.fill();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn mixes_colors() {
        assert_eq!(mix(0x000000, 0xD1D856, 0.0), 0x000000);
        assert_eq!(mix(0x000000, 0xD1D856, 1.0), 0xD1D856);
        assert_eq!(mix(0x000000, 0x020406, 0.5), 0x010203);
    }
}
