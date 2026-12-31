//! デーモンから `atelier-popup` に渡す表示内容。1件を JSON 1行（JSON Lines）にして標準入力に書く。
//!
//! デーモンとポップアップで型を二重に定義しないように、両方が依存できるこの crate に置く。
//!
//! やり取り:
//! - デーモン → ポップアップ（stdin）: [`PopupMessage`] を1行ずつ
//! - ポップアップ → デーモン（stdout）: 1件表示するたびに [`ACK`] を1行。
//!   返事の前に終了していれば、デーモンは表示されなかったと分かる

use serde::{Deserialize, Serialize};

use crate::geometry;

/// 表示したことを知らせる返事。
pub const ACK: &str = "ok";

/// 画面に出せない環境（layer-shell が無い・display を開けない）で終わるときの終了コード。
pub const EXIT_UNSUPPORTED: u8 = 3;

/// 表示する名前の長さの上限（文字数）。
const MAX_NAME_CHARS: usize = 40;

/// 配列図のキー数の上限。
const MAX_KEYS: usize = 300;

/// 配列図のキー1個の形。単位は KLE の 1u。何を割り当てているかは渡さない。
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct PopupKey {
    /// 回転する前の左上。
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
    /// 回転角（度、時計回り）と回転の中心。
    pub r: f64,
    pub rx: f64,
    pub ry: f64,
}

/// 配列図全体の外接矩形（左・上・右・下）。描けない内容なら `None`。
///
/// 元の vial.json は機器から来るので信用しない。デーモン（送る前）とポップアップ（描く前）の両方で使う。
pub fn diagram_bounds(keys: &[PopupKey]) -> Option<[f64; 4]> {
    if keys.is_empty() || keys.len() > MAX_KEYS {
        return None;
    }
    let mut all = [f64::INFINITY, f64::INFINITY, f64::NEG_INFINITY, f64::NEG_INFINITY];
    for k in keys {
        // NaN や無限大は、範囲の判定がすべて偽になるのでここで落ちる
        let size = |v: f64| (0.2..=20.0).contains(&v);
        let place = |v: f64| (-100.0..=100.0).contains(&v);
        let angle = (-360.0..=360.0).contains(&k.r);
        if !(size(k.w) && size(k.h) && angle && [k.x, k.y, k.rx, k.ry].into_iter().all(place)) {
            return None;
        }
        let b = geometry::bounds(k.x, k.y, k.w, k.h, k.r, k.rx, k.ry);
        all = [
            all[0].min(b[0]),
            all[1].min(b[1]),
            all[2].max(b[2]),
            all[3].max(b[3]),
        ];
    }
    let (width, height) = (all[2] - all[0], all[3] - all[1]);
    let reasonable = width <= 60.0 && height <= 30.0 && (0.1..=16.0).contains(&(width / height));
    reasonable.then_some(all)
}

/// 表示内容。`type` で種類を見分ける（Dart の sealed class を JSON にしたようなもの）。
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum PopupMessage {
    /// 接続の変化。
    Connection {
        target: Target,
        action: Action,
        /// USB 機器が名乗る文字列なので信用しない。表示には [`PopupMessage::text`] を使う。
        name: String,
        /// 配列図。無ければ、アイコンと1行の小さい形で出す。
        #[serde(default, skip_serializing_if = "Option::is_none")]
        layout: Option<Vec<PopupKey>>,
    },
}

/// 何の接続が変わったか。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Target {
    Keyboard,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Action {
    Connected,
    Disconnected,
}

impl PopupMessage {
    /// 表示用の名前（無害化したもの）。
    pub fn display_name(&self) -> String {
        match self {
            Self::Connection { target, name, .. } => {
                let name = sanitize_name(name);
                if name.is_empty() {
                    match target {
                        Target::Keyboard => "キーボード".into(),
                    }
                } else {
                    name
                }
            }
        }
    }

    /// 何が起きたかを表す短い言葉。
    pub fn status(&self) -> &'static str {
        match self {
            Self::Connection { action, .. } => match action {
                Action::Connected => "接続しました",
                Action::Disconnected => "取り外しました",
            },
        }
    }

    /// 通知や小さい形に出す1行（プレーンテキスト）。
    pub fn text(&self) -> String {
        format!("{} を{}", self.display_name(), self.status())
    }
}

/// 制御文字と改行を空白にし、長すぎる分は「…」にする。
fn sanitize_name(name: &str) -> String {
    let cleaned: String = name
        .chars()
        .map(|c| {
            if c.is_control() || matches!(c, '\u{2028}' | '\u{2029}') {
                ' '
            } else {
                c
            }
        })
        .collect();
    let cleaned = cleaned.trim();
    if cleaned.chars().count() <= MAX_NAME_CHARS {
        cleaned.to_owned()
    } else {
        let head: String = cleaned.chars().take(MAX_NAME_CHARS - 1).collect();
        format!("{head}…")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn message(action: Action, name: &str) -> PopupMessage {
        PopupMessage::Connection {
            target: Target::Keyboard,
            action,
            name: name.into(),
            layout: None,
        }
    }

    fn key(x: f64, y: f64) -> PopupKey {
        PopupKey {
            x,
            y,
            w: 1.0,
            h: 1.0,
            r: 0.0,
            rx: 0.0,
            ry: 0.0,
        }
    }

    #[test]
    fn layout_is_optional_and_round_trips() {
        let mut m = message(Action::Connected, "K");
        assert!(!serde_json::to_string(&m).unwrap().contains("layout"));
        let PopupMessage::Connection { layout, .. } = &mut m;
        *layout = Some(vec![key(0.0, 0.0)]);
        let line = serde_json::to_string(&m).unwrap();
        assert_eq!(serde_json::from_str::<PopupMessage>(&line).unwrap(), m);
    }

    #[test]
    fn diagram_bounds_rejects_unusable_layouts() {
        assert_eq!(
            diagram_bounds(&[key(0.0, 0.0), key(14.0, 4.0)]),
            Some([0.0, 0.0, 15.0, 5.0])
        );
        let with = |f: fn(&mut PopupKey)| {
            let mut k = key(0.0, 0.0);
            f(&mut k);
            diagram_bounds(&[k])
        };
        assert!(with(|k| k.w = 0.0).is_none());
        assert!(with(|k| k.h = -1.0).is_none());
        assert!(with(|k| k.x = f64::NAN).is_none());
        assert!(with(|k| k.y = f64::INFINITY).is_none());
        assert!(with(|k| k.rx = 1e9).is_none());
        assert!(with(|k| k.r = 1e9).is_none());
        assert!(diagram_bounds(&[]).is_none());
        assert!(diagram_bounds(&vec![key(0.0, 0.0); MAX_KEYS + 1]).is_none());
        // 極端な縦横比と、広すぎる配列
        assert!(diagram_bounds(&[key(0.0, 0.0), key(20.0, 0.0)]).is_none());
        assert!(diagram_bounds(&[key(0.0, 0.0), key(80.0, 20.0)]).is_none());
    }

    #[test]
    fn json_round_trip_is_one_line() {
        let m = message(Action::Connected, "-a\n\"<b>&");
        let line = serde_json::to_string(&m).unwrap();
        assert!(!line.contains('\n'));
        assert_eq!(serde_json::from_str::<PopupMessage>(&line).unwrap(), m);
        let fixed = r#"{"type":"connection","target":"keyboard","action":"disconnected","name":"K"}"#;
        assert_eq!(
            serde_json::from_str::<PopupMessage>(fixed).unwrap(),
            message(Action::Disconnected, "K")
        );
    }

    #[test]
    fn unknown_type_and_target_are_errors() {
        for line in [
            r#"{"type":"volume","value":1}"#,
            r#"{"type":"connection","target":"mouse","action":"connected","name":"K"}"#,
            "not json",
        ] {
            assert!(serde_json::from_str::<PopupMessage>(line).is_err(), "{line}");
        }
    }

    #[test]
    fn text_is_built_from_a_cleaned_name() {
        assert_eq!(message(Action::Connected, "Board").text(), "Board を接続しました");
        assert_eq!(
            message(Action::Disconnected, "a\nb\u{0}<i>").text(),
            "a b <i> を取り外しました"
        );
        assert_eq!(
            message(Action::Connected, " \n ").text(),
            "キーボード を接続しました"
        );
        let long = "あ".repeat(100);
        let expected = format!("{}… を接続しました", "あ".repeat(39));
        assert_eq!(message(Action::Connected, &long).text(), expected);
    }
}
