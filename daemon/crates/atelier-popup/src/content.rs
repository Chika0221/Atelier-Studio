//! GTK に触れない部分（行の解釈・アイコンの選択・配色・配列図の縮尺）。

use atelier_core::geometry;
use atelier_core::popup::{Action, PopupKey, PopupMessage, Target, diagram_bounds};

const KEYBOARD_SVG: &str = include_str!("../../../../assets/icons/keyboard.svg");
const PLUG_OFF_SVG: &str = include_str!("../../../../assets/icons/plug-off.svg");

/// 配列図の最大の大きさ（px）。
const MAX_WIDTH: f64 = 360.0;
const MAX_HEIGHT: f64 = 130.0;
/// 1u の最大の大きさ。小さい配列のキーが大きくなりすぎないようにする。
const MAX_UNIT: f64 = 28.0;

/// 入力の1行を解釈する。壊れた行や知らない種類はエラー（呼び出し側でログに残して捨てる）。
pub fn parse_line(line: &[u8]) -> Result<PopupMessage, String> {
    serde_json::from_slice(line).map_err(|e| e.to_string())
}

/// 小さい形に出すアイコン（SVG の文字列）。
pub fn icon(message: &PopupMessage) -> &'static str {
    match message {
        PopupMessage::Connection { target, action, .. } => match (target, action) {
            (Target::Keyboard, Action::Connected) => KEYBOARD_SVG,
            (Target::Keyboard, Action::Disconnected) => PLUG_OFF_SVG,
        },
    }
}

/// 縮尺を決めた配列図。
#[derive(Debug, Clone, PartialEq)]
pub struct Diagram {
    /// 左上が (0, 0) になるようにしたキー（1u 単位）。
    pub keys: Vec<PopupKey>,
    /// 1u あたりの px。
    pub unit: f64,
    pub width: f64,
    pub height: f64,
}

impl Diagram {
    /// 接続の知らせで、描ける配列図があるときだけ返す。受け取った値はもう一度確かめる。
    pub fn of(message: &PopupMessage) -> Option<Self> {
        let PopupMessage::Connection { action, layout, .. } = message;
        if *action != Action::Connected {
            return None;
        }
        let keys = layout.as_deref()?;
        let [left, top, right, bottom] = diagram_bounds(keys)?;
        let unit = MAX_UNIT
            .min(MAX_WIDTH / (right - left))
            .min(MAX_HEIGHT / (bottom - top));
        let keys = keys
            .iter()
            .map(|k| PopupKey {
                x: k.x - left,
                y: k.y - top,
                rx: k.rx - left,
                ry: k.ry - top,
                ..*k
            })
            .collect();
        Some(Self {
            keys,
            unit,
            width: (right - left) * unit,
            height: (bottom - top) * unit,
        })
    }

    /// キーの中心の、図の中心からの距離（いちばん遠いキーが 1）。並びは `keys` と同じ。
    pub fn distances(&self) -> Vec<f64> {
        let (mx, my) = (self.width / self.unit / 2.0, self.height / self.unit / 2.0);
        let raw: Vec<f64> = self
            .keys
            .iter()
            .map(|k| {
                // 回転したキーは、外接矩形の中心が回転後のキーの中心になる
                let [l, t, r, b] = geometry::bounds(k.x, k.y, k.w, k.h, k.r, k.rx, k.ry);
                ((l + r) / 2.0 - mx).hypot((t + b) / 2.0 - my)
            })
            .collect();
        let max = raw.iter().copied().fold(0.0, f64::max);
        raw.iter()
            .map(|d| if max > 0.0 { d / max } else { 0.0 })
            .collect()
    }
}

/// SVG の `<path>` の `d` 属性を順に取り出す。
///
/// このリポジトリのアイコン（24×24、線だけの path）に限った読み方。画像ローダーを使わずに、
/// GTK の `gsk::Path` で文字色の線として描く。
pub fn path_data(svg: &str) -> impl Iterator<Item = &str> {
    svg.split(" d=\"")
        .skip(1)
        .filter_map(|rest| rest.split_once('"').map(|(d, _)| d))
}

/// 配色（0xRRGGBB）。`lib/app/theme.dart` の明暗のトークンに合わせる。
#[derive(Debug, PartialEq)]
pub struct Palette {
    /// カードの地（明: surfaceContainerLowest、暗: surfaceContainerHigh）。
    pub card: u32,
    /// outlineVariant
    pub border: u32,
    /// onSurface
    pub text: u32,
    /// onSurfaceVariant
    pub muted: u32,
    /// キーの地（明: surfaceContainerHighest、暗: tertiaryContainer）。
    pub key: u32,
    /// primary（明暗共通の黄色）
    pub accent: u32,
}

pub const LIGHT: Palette = Palette {
    card: 0xFCFEFD,
    border: 0xC6CAC8,
    text: 0x242625,
    muted: 0x5B5F5C,
    key: 0xD5D8D6,
    accent: 0xD1D856,
};

pub const DARK: Palette = Palette {
    card: 0x242625,
    border: 0x5B5F5C,
    text: 0xF1F4F3,
    muted: 0xB8BCB9,
    key: 0x4D514F,
    accent: 0xD1D856,
};

impl Palette {
    /// 文字と余白の CSS。カードの地と配列図は cairo で描く。
    pub fn css(&self) -> String {
        format!(
            "window.atelier-popup {{ background: transparent; }}
             .atelier-content {{ color: #{text:06X}; font-size: 15px; }}
             .atelier-small {{ padding: 15px 23px; }}
             .atelier-big {{ padding: 17px 23px 13px; }}
             .atelier-status {{ color: #{muted:06X}; font-size: 12px; }}",
            text = self.text,
            muted = self.muted,
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn connected(keys: Vec<(f64, f64)>) -> PopupMessage {
        PopupMessage::Connection {
            target: Target::Keyboard,
            action: Action::Connected,
            name: "K".into(),
            layout: Some(
                keys.into_iter()
                    .map(|(x, y)| PopupKey {
                        x,
                        y,
                        w: 1.0,
                        h: 1.0,
                        r: 0.0,
                        rx: 0.0,
                        ry: 0.0,
                    })
                    .collect(),
            ),
        }
    }

    #[test]
    fn parses_lines_and_picks_icons() {
        let line = br#"{"type":"connection","target":"keyboard","action":"disconnected","name":"-x"}"#;
        let message = parse_line(line).unwrap();
        assert_eq!(icon(&message), PLUG_OFF_SVG);
        assert_eq!(message.text(), "-x を取り外しました");
        assert_eq!(Diagram::of(&message), None);
        for broken in [&b""[..], b"{", b"\xff\xfe", br#"{"type":"other"}"#] {
            assert!(parse_line(broken).is_err(), "{broken:?}");
        }
    }

    #[test]
    fn diagram_fits_in_the_box() {
        let d = Diagram::of(&connected(vec![(2.0, 2.0), (16.0, 6.0)])).unwrap();
        assert_eq!((d.width, d.height, d.unit), (360.0, 120.0, 24.0));
        assert_eq!((d.keys[0].x, d.keys[0].y), (0.0, 0.0));
        let one = Diagram::of(&connected(vec![(0.0, 0.0)])).unwrap();
        assert_eq!((one.unit, one.distances()), (28.0, vec![0.0]));
        let tall = Diagram::of(&connected(vec![(0.0, 0.0), (0.0, 9.0)])).unwrap();
        assert_eq!(tall.height, 130.0);
        assert_eq!(Diagram::of(&connected(vec![])), None);
        assert_eq!(Diagram::of(&connected(vec![(1e9, 0.0)])), None);
    }

    #[test]
    fn distances_grow_from_the_center() {
        let d = Diagram::of(&connected(vec![(0.0, 0.0), (1.0, 0.0), (2.0, 0.0)])).unwrap();
        assert_eq!(d.distances(), [1.0, 0.0, 1.0]);
    }

    #[test]
    fn icons_have_paths() {
        assert_eq!(path_data(KEYBOARD_SVG).count(), 2);
        assert_eq!(path_data(PLUG_OFF_SVG).count(), 3);
        assert!(path_data(KEYBOARD_SVG).all(|d| d.starts_with('M')));
    }
}
