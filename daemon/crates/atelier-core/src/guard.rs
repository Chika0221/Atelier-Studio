//! エージェント向けのガードレールのうち、I/O の要らない検査（上位仕様 7.7.5.3 の G3・G4）。
//!
//! - G3 脱出経路: 書いた後のキーマップで、レイヤー0 の基本キーとレイヤー0 へ戻る手段が残っているか
//! - G4 禁止キーコード: `QK_BOOT` / `QK_REBOOT` / `QK_CLEAR_EEPROM` を書かせない
//!
//! G3 は「**書く前は満たしていたのに、書いた後に満たさなくなったもの**」だけを咎める。
//! 英字の無いマクロパッドのように最初から満たさない配列でも、他の変更を止めないため。

use crate::keycode::KeycodeVersion;
use crate::keycode_names::{LayerOp, dangerous_keycodes, format_keycode, layer_key};

/// 検査で見つかった問題1件。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Finding {
    /// `"G3"` / `"G4"`。
    pub guard: &'static str,
    /// 機械が読む短いコード（`escape_keys_missing` など）。
    pub code: &'static str,
    /// 人が読む説明（直し方つき）。
    pub message: String,
}

/// 書こうとしている1キー。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Write {
    pub layer: u8,
    pub row: u8,
    pub col: u8,
    pub keycode: u16,
}

/// G4: 禁止キーコードを書こうとしていないか。
pub fn check_forbidden(version: KeycodeVersion, writes: &[Write]) -> Vec<Finding> {
    let danger = dangerous_keycodes(version);
    writes
        .iter()
        .filter_map(|w| {
            danger.iter().find(|(k, _)| *k == w.keycode).map(|(_, name)| Finding {
                guard: "G4",
                code: "forbidden_keycode",
                message: format!(
                    "L{} R{}C{} に {name} は書けません（押すとキーボードが使えなくなります）。別のキーコードにしてください",
                    w.layer, w.row, w.col
                ),
            })
        })
        .collect()
}

/// 書き込み後の状態を (名前, キーコード) で言うための、必須キー。
const REQUIRED: &[(u16, &str)] = &[(0x28, "KC_ENT"), (0x29, "KC_ESC"), (0x2A, "KC_BSPC")];

fn layer0_has(layers: &[Vec<Vec<u16>>], kc: u16) -> bool {
    layers
        .first()
        .is_some_and(|l| l.iter().any(|row| row.contains(&kc)))
}

fn any_key(layers: &[Vec<Vec<u16>>], f: impl Fn(u16) -> bool) -> bool {
    layers
        .iter()
        .any(|l| l.iter().any(|row| row.iter().any(|&k| f(k))))
}

fn layer_has(layers: &[Vec<Vec<u16>>], layer: usize, f: impl Fn(u16) -> bool) -> bool {
    layers
        .get(layer)
        .is_some_and(|l| l.iter().any(|row| row.iter().any(|&k| f(k))))
}

/// レイヤー `l`（1 以上）から、レイヤー0 へ戻る手段があるか。
///
/// 常駐的に入れる手段（`TO` / `TG` / `DF` / `TT`）がどこにも無いレイヤーは、押している間だけ入る
/// （`MO` など）ので、離せば戻る。常駐的に入れるレイヤーには、`TO(0)`・`DF(0)`・自分自身の `TG` / `TT` を要る。
fn can_return(version: KeycodeVersion, layers: &[Vec<Vec<u16>>], l: usize) -> bool {
    let target = l as u8;
    let sticky = any_key(layers, |k| {
        matches!(
            layer_key(version, k),
            Some((LayerOp::To | LayerOp::Toggle | LayerOp::Default | LayerOp::TapToggle, n)) if n == target
        )
    });
    if !sticky {
        return true;
    }
    layer_has(layers, l, |k| match layer_key(version, k) {
        Some((LayerOp::To | LayerOp::Default, 0)) => true,
        Some((LayerOp::Toggle | LayerOp::TapToggle, n)) => n == target,
        _ => false,
    })
}

/// G3: 脱出経路。`before` が書く前、`after` が書いた後の全レイヤー（`keymap[layer][row][col]`）。
pub fn check_escape(
    version: KeycodeVersion,
    before: &[Vec<Vec<u16>>],
    after: &[Vec<Vec<u16>>],
) -> Vec<Finding> {
    let mut out = Vec::new();

    // (a) レイヤー0 の英字26・Enter・Esc・Backspace
    let wanted = (0x04u16..=0x1D)
        .map(|k| (k, format_keycode(version, k)))
        .chain(REQUIRED.iter().map(|&(k, n)| (k, n.to_owned())));
    let lost: Vec<String> = wanted
        .filter(|(k, _)| layer0_has(before, *k) && !layer0_has(after, *k))
        .map(|(_, n)| n)
        .collect();
    if !lost.is_empty() {
        out.push(Finding {
            guard: "G3",
            code: "escape_keys_missing",
            message: format!(
                "レイヤー0 から {} が無くなります。キーボードだけで `atelier undo` を打てなくなるので、レイヤー0 に残してください",
                lost.join(", ")
            ),
        });
    }

    // (b) どのレイヤーからもレイヤー0 へ戻れる
    for l in 1..after.len() {
        let was_ok = l >= before.len() || can_return(version, before, l);
        if was_ok && !can_return(version, after, l) {
            out.push(Finding {
                guard: "G3",
                code: "no_way_back",
                message: format!(
                    "レイヤー{l} からレイヤー0 へ戻る手段（TO(0)・DF(0)・TG({l})）が無くなります。レイヤー{l} に TO(0) を置いてください"
                ),
            });
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use KeycodeVersion::V6;

    /// 1 行に A〜Z・Enter・Esc・Bspc を並べたレイヤー0 と、MO と TG のあるレイヤー1。
    fn base() -> Vec<Vec<Vec<u16>>> {
        let mut l0: Vec<u16> = (0x04..=0x1D).collect();
        l0.extend([0x28, 0x29, 0x2A]);
        l0.push(0x5221); // MO(1)
        let l1 = vec![0x01u16; l0.len()];
        vec![vec![l0], vec![l1]]
    }

    #[test]
    fn untouched_is_fine() {
        assert!(check_escape(V6, &base(), &base()).is_empty());
    }

    #[test]
    fn all_no_is_blocked() {
        let before = base();
        let after: Vec<Vec<Vec<u16>>> = before.iter().map(|l| vec![vec![0u16; l[0].len()]; 1]).collect();
        let f = check_escape(V6, &before, &after);
        assert!(f.iter().any(|f| f.code == "escape_keys_missing"), "{f:?}");
    }

    #[test]
    fn losing_one_required_key_is_reported_by_name() {
        let before = base();
        let mut after = base();
        after[0][0][28] = 0; // Backspace の位置を NO に
        let f = check_escape(V6, &before, &after);
        assert_eq!(f.len(), 1);
        assert!(f[0].message.contains("KC_BSPC"), "{}", f[0].message);
    }

    #[test]
    fn already_missing_keys_are_not_blamed() {
        let mut before = base();
        before[0][0] = vec![0x04, 0x05, 0x5221]; // 英字がほぼ無い配列
        let after = before.clone();
        assert!(check_escape(V6, &before, &after).is_empty());
    }

    #[test]
    fn sticky_layer_needs_a_way_back() {
        let before = base();
        let mut after = base();
        after[0][0][0] = 0x5261; // 何かを TG(1) にする
        after[0][0].push(0x04); // 英字はそのまま残す
        // 英字 A の位置を潰したので、A を末尾に足して (a) を満たし、(b) だけを見る
        let f = check_escape(V6, &before, &after);
        assert!(f.iter().any(|f| f.code == "no_way_back"), "{f:?}");
        // レイヤー1 に TG(1) を置けば通る
        after[1][0][0] = 0x5261;
        let f = check_escape(V6, &before, &after);
        assert!(!f.iter().any(|f| f.code == "no_way_back"), "{f:?}");
    }

    #[test]
    fn forbidden_keycodes_are_found() {
        let w = |kc| Write {
            layer: 0,
            row: 0,
            col: 0,
            keycode: kc,
        };
        assert_eq!(check_forbidden(V6, &[w(0x7C00)]).len(), 1);
        assert_eq!(check_forbidden(V6, &[w(0x7C01)]).len(), 1);
        assert_eq!(check_forbidden(V6, &[w(0x7C03)]).len(), 1);
        assert!(check_forbidden(V6, &[w(0x04)]).is_empty());
    }
}
